package org.pkuism.flutter_saf

import android.app.Activity
import android.app.Activity.RESULT_OK
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.util.Pair
import androidx.annotation.Keep
import androidx.core.net.toUri
import androidx.documentfile.provider.DocumentFile
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import io.flutter.plugin.common.PluginRegistry
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference


/** FlutterSafPlugin */
class FlutterSafPlugin: FlutterPlugin, MethodCallHandler, PluginRegistry.ActivityResultListener, ActivityAware {
  /// The MethodChannel that will the communication between Flutter and native Android
  ///
  /// This local reference serves to register the plugin with the Flutter Engine and unregister it
  /// when the Flutter Engine is detached from the Activity
  private lateinit var channel : MethodChannel
  private lateinit var metadataChannel: MethodChannel
  private lateinit var fileMgr : SAFPathWrapper
  private var currentPageWriterConcurrency = 4
  private val pageWriters = ThreadPoolExecutor(
    4,
    4,
    30L,
    TimeUnit.SECONDS,
    LinkedBlockingQueue()
  ).apply { allowCoreThreadTimeOut(true) }
  private val sizeWorkers = ThreadPoolExecutor(
    2,
    2,
    30L,
    TimeUnit.SECONDS,
    LinkedBlockingQueue()
  ).apply { allowCoreThreadTimeOut(true) }
  private lateinit var result: Result

  @Synchronized
  private fun updatePageWriterConcurrency(requested: Int?) {
    if (requested == null) return
    val target = requested.coerceIn(1, 8)
    if (target == currentPageWriterConcurrency) return
    if (target > currentPageWriterConcurrency) {
      pageWriters.maximumPoolSize = target
      pageWriters.corePoolSize = target
    } else {
      pageWriters.corePoolSize = target
      pageWriters.maximumPoolSize = target
    }
    currentPageWriterConcurrency = target
  }
  private lateinit var myActivity: Activity

  private val CODE_AUTHORIZE_NEW_DIR = 0x8000

  override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
    fileMgr = SAFPathWrapper(flutterPluginBinding.applicationContext)
    fileMgr.init()
    channel = MethodChannel(flutterPluginBinding.binaryMessenger, "flutter_saf")
    channel.setMethodCallHandler(this)
    val messenger = flutterPluginBinding.binaryMessenger
    metadataChannel = MethodChannel(messenger, "flutter_saf/metadata",
      io.flutter.plugin.common.StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue())
    metadataChannel.setMethodCallHandler { call, reply ->
      when (call.method) {
        "writeNewPage" -> {
          updatePageWriterConcurrency(call.argument<Number>("concurrency")?.toInt())
          pageWriters.execute {
            try {
              fileMgr.writeNewPage(call.argument<Int>("parent")!!, call.argument<String>("name")!!, call.argument<ByteArray>("bytes")!!)
              reply.success(null)
            } catch (e: Exception) { reply.error("page_write_failed", e.message, null) }
          }
        }
        "fileSizes" -> try {
          reply.success(fileMgr.fileSizes(call.arguments as String))
        } catch (e: Exception) {
          reply.error("list_failed", e.message, null)
        }
        "directorySize" -> {
          val path = call.arguments as? String
          if (path == null) {
            reply.error("size_failed", "Path is required", null)
          } else {
            try {
              sizeWorkers.execute {
                try {
                  reply.success(fileMgr.directorySize(path))
                } catch (e: Throwable) {
                  reply.error("size_failed", e.message, null)
                }
              }
            } catch (e: Throwable) {
              reply.error("size_failed", e.message, null)
            }
          }
        }
        "scanComicDirectory" -> try {
          val args = call.arguments as Map<*, *>
          val path = args["path"] as String
          @Suppress("UNCHECKED_CAST")
          val exts = (args["imageExtensions"] as? List<String>)
            ?.map { it.lowercase(java.util.Locale.ROOT) }
            ?.toSet() ?: emptySet()
          reply.success(fileMgr.scanComicDirectory(path, exts))
        } catch (e: Throwable) {
          reply.error("scan_failed", e.message, null)
        }
        "startCopyToSaf" -> try {
          val args = call.arguments as Map<*, *>
          val src = args["src"] as String
          val dst = args["dst"] as String
          val concurrency = (args["concurrency"] as? Number)?.toInt() ?: 6
          reply.success(fileMgr.startCopyToSaf(src, dst, concurrency))
        } catch (e: Exception) {
          reply.error("copy_start_failed", e.message, null)
        }
        "copyStatus" -> try {
          reply.success(fileMgr.copyStatus(call.arguments as String))
        } catch (e: Exception) {
          reply.error("copy_status_failed", e.message, null)
        }
        "cancelCopy" -> {
          fileMgr.cancelCopy(call.arguments as String)
          reply.success(null)
        }
        else -> reply.notImplemented()
      }
    }
  }

  override fun onMethodCall(call: MethodCall, res: Result) {
    result = res
    when (call.method) {
      "pick" -> {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
        intent.addFlags(
          Intent.FLAG_GRANT_READ_URI_PERMISSION
                  or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                  or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        myActivity.startActivityForResult(intent, CODE_AUTHORIZE_NEW_DIR)
      }
      "getMediaPrefix" -> {
        res.success(fileMgr.mediaTypePrefix)
      }
    }
  }

  override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    metadataChannel.setMethodCallHandler(null)
    pageWriters.shutdown()
    sizeWorkers.shutdownNow()
    fileMgr.shutdown()
    channel.setMethodCallHandler(null)
  }

  override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
    if(requestCode == CODE_AUTHORIZE_NEW_DIR) {
      result.success(fileMgr.handleIntentResult(resultCode, data))
      return true
    }
    return false
  }

  override fun onAttachedToActivity(binding: ActivityPluginBinding) {
    myActivity = binding.activity
    binding.addActivityResultListener(this)
  }

  override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
    myActivity = binding.activity
    binding.addActivityResultListener(this)
  }

  override fun onDetachedFromActivity() { }
  override fun onDetachedFromActivityForConfigChanges() { }
}

class RefCountUri(
  var uri: Uri,
  var parentUri: Uri? = null,
  var name: String? = null,
  var isDir: Boolean? = null,
) {
  var refCount: Int = 1
}

private data class HandleSnapshot(
  val uri: Uri,
  val parentUri: Uri?,
  val name: String?,
  val isDir: Boolean?,
)

class SAFPathWrapper(private val myContext: Context) {
  val mediaTypePrefix: String = "android://"
  private val _roots: ConcurrentHashMap<String, Uri> = ConcurrentHashMap()
  private val _dirCache = SafDirectoryCache<Uri>()
  private val _uriHandles: HashMap<Uri, Int> = HashMap()
  private var nextHandle = 0
  private val _handles: HashMap<Int, RefCountUri> = HashMap()
  private val _copyJobs = ConcurrentHashMap<String, CopyJob>()
  private val _copySeq = AtomicInteger(0)
  @Volatile private var _shutdown = false
  private val _activeSizePools = ConcurrentHashMap.newKeySet<ExecutorService>()

  private data class CopyJob(
    val totalFiles: AtomicInteger = AtomicInteger(0),
    val totalBytes: AtomicLong = AtomicLong(0),
    val completedFiles: AtomicInteger = AtomicInteger(0),
    val completedBytes: AtomicLong = AtomicLong(0),
    val scanning: AtomicBoolean = AtomicBoolean(true),
    val done: AtomicBoolean = AtomicBoolean(false),
    val cancelled: AtomicBoolean = AtomicBoolean(false),
    val error: AtomicReference<String?> = AtomicReference(null)
  )

  private data class CopyItem(
    val localFile: File?,
    val srcUri: Uri?,
    val parentRel: String,
    val expectedSize: Long?,
    val name: String
  )

  private fun getRootUri(rootId: String): Uri? {
    return _roots.getOrDefault(rootId, null)
  }

  private fun getRootUriByName(path: String): Pair<Int, Uri>? {
    val key = _roots.keys.filter { path == it || path.startsWith("$it/") }
      .maxByOrNull { it.length } ?: return null
    return Pair(key.length, _roots[key]!!)
  }

  private data class ResolvedDoc(
    val uri: Uri,
    val parentUri: Uri?,
    val name: String?,
    val isDir: Boolean,
  )

  private fun loadChildren(parent: Uri): Map<String, SafDirectoryCache.ChildNode<Uri>> {
    val expectedVersion = _dirCache.currentVersion(parent)
    val uri = DocumentsContract.buildChildDocumentsUriUsingTree(
      parent,
      DocumentsContract.getDocumentId(parent),
    )
    val cursor = myContext.contentResolver.query(
      uri,
      arrayOf(
        DocumentsContract.Document.COLUMN_DOCUMENT_ID,
        DocumentsContract.Document.COLUMN_DISPLAY_NAME,
        DocumentsContract.Document.COLUMN_MIME_TYPE,
      ),
      null,
      null,
      null,
    ) ?: throw java.io.IOException("Provider did not return children")
    val entries = HashMap<String, SafDirectoryCache.ChildNode<Uri>>()
    var complete = true
    cursor.use { c ->
      while (c.moveToNext()) {
        val docId = c.getString(0)
        val name = c.getString(1)
        if (docId == null || name == null) {
          complete = false
          continue
        }
        val mime = c.getString(2)
        val childUri = DocumentsContract.buildDocumentUriUsingTree(parent, docId)
        val isDir = mime == DocumentsContract.Document.MIME_TYPE_DIR
        entries[name] = SafDirectoryCache.ChildNode(childUri, isDir)
      }
    }
    if (complete) {
      _dirCache.putListingIfCurrent(parent, expectedVersion, entries)
    }
    return entries
  }

  private fun childNode(
    parent: Uri,
    name: String,
    refreshOnMiss: Boolean = true,
  ): SafDirectoryCache.ChildNode<Uri>? {
    if (_dirCache.hasListing(parent)) {
      _dirCache.getChild(parent, name)?.let { return it }
      if (!refreshOnMiss) return null
    }
    return loadChildren(parent)[name]
  }

  private fun child(parent: Uri, name: String, refreshOnMiss: Boolean = true): Uri? =
    childNode(parent, name, refreshOnMiss)?.uri

  private fun resolveNode(
    path: String,
    create: Boolean = false,
    recursive: Boolean = false,
    isFile: Boolean = false,
    type: String = "application/octet-stream",
  ): ResolvedDoc? {
    val root = getRootUriByName(path) ?: return null
    var current = DocumentsContract.buildDocumentUriUsingTree(
      root.second,
      DocumentsContract.getTreeDocumentId(root.second),
    )
    val relative = path.substring(root.first).removePrefix("/")
    if (relative.isEmpty()) {
      return ResolvedDoc(current, null, null, true)
    }
    val segments = relative.split("/")
    if (segments.any { it.isEmpty() || it == "." || it == ".." }) return null
    var parentUri: Uri? = null
    var lastName: String? = null
    var currentIsDir = true
    for ((index, name) in segments.withIndex()) {
      val last = index == segments.lastIndex
      val parent = current
      val found = childNode(parent, name, refreshOnMiss = true)
      val nextIsDir: Boolean
      current = if (found != null) {
        nextIsDir = found.isDir
        found.uri
      } else if (create && (last || recursive)) {
        val createMime = if (last && isFile) type else DocumentsContract.Document.MIME_TYPE_DIR
        val created = createFile(parent, name, createMime) ?: return null
        _dirCache.invalidateDir(parent)
        nextIsDir = !(last && isFile)
        created
      } else {
        return null
      }
      if ((!last || (create && !isFile)) && !nextIsDir) return null
      if (last && create && isFile && nextIsDir) return null
      parentUri = parent
      lastName = name
      currentIsDir = nextIsDir
    }
    return ResolvedDoc(current, parentUri, lastName, currentIsDir)
  }

  private fun resolve(
    path: String,
    create: Boolean = false,
    recursive: Boolean = false,
    isFile: Boolean = false,
    type: String = "application/octet-stream",
  ): Uri? = resolveNode(path, create, recursive, isFile, type)?.uri

  // Query size on the child cursor, without reopening every file by path.
  fun fileSizes(path: String): Map<String, Long> {
    require(path.startsWith(mediaTypePrefix))
    val parent = resolve(path.removePrefix(mediaTypePrefix)) ?: return emptyMap()
    val children = DocumentsContract.buildChildDocumentsUriUsingTree(parent, DocumentsContract.getDocumentId(parent))
    val sizes = mutableMapOf<String, Long>()
    val resolver = myContext.contentResolver
    val cursor = resolver.query(children, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME, DocumentsContract.Document.COLUMN_SIZE,
      DocumentsContract.Document.COLUMN_MIME_TYPE, DocumentsContract.Document.COLUMN_DOCUMENT_ID), null, null, null)
      ?: throw java.io.IOException("Provider did not return children")
    cursor.use { c ->
      while (c.moveToNext()) {
        if (c.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR) continue
        val name = c.getString(0) ?: continue
        sizes[name] = if (!c.isNull(1)) c.getLong(1) else {
          val uri = DocumentsContract.buildDocumentUriUsingTree(parent, c.getString(3))
          resolver.openInputStream(uri)?.use { if (it.read() < 0) 0L else 1L } ?: 0L
        }
      }
    }
    return sizes
  }

  private fun requireValidDocumentName(name: String?): String {
    if (name.isNullOrEmpty() || name == "." || name == ".." || name.contains("/")) {
      throw IOException("Invalid document name")
    }
    return name
  }

  private fun isImageDocumentName(name: String, imageExtensions: Set<String>): Boolean {
    val dot = name.lastIndexOf('.')
    if (dot < 0) return false
    val ext = name.substring(dot + 1).lowercase(java.util.Locale.ROOT)
    return imageExtensions.contains(ext)
  }

  // Scan a comic directory directly via ContentResolver without allocating
  // document handles for every file or bouncing each chapter through Dart.
  fun scanComicDirectory(path: String, imageExtensions: Set<String>): Map<String, Any?>? {
    require(path.startsWith(mediaTypePrefix))
    if (_shutdown) return null
    val comicUri = resolve(path.removePrefix(mediaTypePrefix)) ?: return null
    if (!isUriDir(comicUri)) return null
    val resolver = myContext.contentResolver
    val rootChildrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(
      comicUri,
      DocumentsContract.getDocumentId(comicUri)
    )
    val rootImages = ArrayList<String>()
    val chapterDirs = ArrayList<kotlin.Pair<String, Uri>>()
    val rootCacheEntries = HashMap<String, SafDirectoryCache.ChildNode<Uri>>()
    val rootExpectedVersion = _dirCache.currentVersion(comicUri)
    val rootCursor = resolver.query(
      rootChildrenUri,
      arrayOf(
        DocumentsContract.Document.COLUMN_DOCUMENT_ID,
        DocumentsContract.Document.COLUMN_DISPLAY_NAME,
        DocumentsContract.Document.COLUMN_MIME_TYPE
      ),
      null,
      null,
      null
    ) ?: throw IOException("Provider did not return children")
    rootCursor.use { c ->
      while (c.moveToNext()) {
        if (_shutdown) return null
        val docId = c.getString(0) ?: throw IOException("Missing document ID")
        val name = requireValidDocumentName(c.getString(1))
        val mime = c.getString(2)
        val childUri = DocumentsContract.buildDocumentUriUsingTree(comicUri, docId)
        val isDir = mime == DocumentsContract.Document.MIME_TYPE_DIR
        rootCacheEntries[name] = SafDirectoryCache.ChildNode(childUri, isDir)
        if (isDir) {
          chapterDirs.add(name to childUri)
        } else if (isImageDocumentName(name, imageExtensions)) {
          rootImages.add(name)
        }
      }
    }
    _dirCache.putListingIfCurrent(comicUri, rootExpectedVersion, rootCacheEntries)

    val invalid = AtomicBoolean(false)
    val invalidChapter = AtomicReference<String?>(null)
    val scanError = AtomicReference<Throwable?>(null)
    val chapterFirstImages = ConcurrentHashMap<String, String>()

    fun scanChapter(chapterName: String, chapterUri: Uri) {
      if (_shutdown || invalid.get() || scanError.get() != null) return
      val childUri = DocumentsContract.buildChildDocumentsUriUsingTree(
        chapterUri,
        DocumentsContract.getDocumentId(chapterUri)
      )
      val chapterExpectedVersion = _dirCache.currentVersion(chapterUri)
      val cursor = resolver.query(
        childUri,
        arrayOf(
          DocumentsContract.Document.COLUMN_DOCUMENT_ID,
          DocumentsContract.Document.COLUMN_DISPLAY_NAME,
          DocumentsContract.Document.COLUMN_MIME_TYPE
        ),
        null,
        null,
        null
      ) ?: throw IOException("Provider did not return children for chapter: $chapterName")
      var firstImage: String? = null
      var completeListing = true
      val chapterEntries = HashMap<String, SafDirectoryCache.ChildNode<Uri>>()
      cursor.use { c ->
        while (c.moveToNext()) {
          if (_shutdown || invalid.get() || scanError.get() != null) return
          val docId = c.getString(0)
          val name = requireValidDocumentName(c.getString(1))
          val mime = c.getString(2)
          if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
            invalidChapter.compareAndSet(null, chapterName)
            invalid.set(true)
            return
          }
          if (docId != null) {
            chapterEntries[name] = SafDirectoryCache.ChildNode(
              DocumentsContract.buildDocumentUriUsingTree(chapterUri, docId),
              false,
            )
          } else {
            completeListing = false
          }
          if (firstImage == null && isImageDocumentName(name, imageExtensions)) {
            firstImage = name
          }
        }
      }
      if (completeListing) {
        _dirCache.putListingIfCurrent(chapterUri, chapterExpectedVersion, chapterEntries)
      }
      firstImage?.let { chapterFirstImages[chapterName] = it }
    }

    if (chapterDirs.size == 1) {
      scanChapter(chapterDirs[0].first, chapterDirs[0].second)
    } else if (chapterDirs.size > 1) {
      val actualWorkers = minOf(4, chapterDirs.size)
      val pool = Executors.newFixedThreadPool(actualWorkers)
      val workQueue = ConcurrentLinkedQueue(chapterDirs)
      val latch = CountDownLatch(actualWorkers)
      try {
        for (i in 0 until actualWorkers) {
          pool.execute {
            try {
              while (!_shutdown && !invalid.get() && scanError.get() == null) {
                val item = workQueue.poll() ?: break
                scanChapter(item.first, item.second)
              }
            } catch (e: Throwable) {
              scanError.compareAndSet(null, e)
            } finally {
              latch.countDown()
            }
          }
        }
        latch.await()
      } finally {
        pool.shutdownNow()
      }
    }

    if (_shutdown) return null
    scanError.get()?.let { throw it }
    if (invalid.get()) {
      return mapOf(
        "invalid" to true,
        "invalidChapter" to invalidChapter.get()
      )
    }
    return mapOf(
      "invalid" to false,
      "rootImages" to rootImages,
      "chapterFirstImages" to HashMap(chapterFirstImages)
    )
  }

  private fun queryFallbackFileSize(uri: Uri): Long {
    return try {
      myContext.contentResolver.openFileDescriptor(uri, "r")?.use {
        it.statSize.coerceAtLeast(0L)
      } ?: 0L
    } catch (_: Exception) {
      0L
    }
  }

  // Sum file sizes recursively via ContentResolver without allocating document
  // handles or bouncing every file through Dart / SAFTaskWorker.
  fun directorySize(path: String): Long? {
    require(path.startsWith(mediaTypePrefix))
    if (_shutdown) return null
    val rootUri = resolve(path.removePrefix(mediaTypePrefix)) ?: return null
    val resolver = myContext.contentResolver
    if (!isUriDir(rootUri)) {
      resolver.query(
        rootUri,
        arrayOf(DocumentsContract.Document.COLUMN_SIZE),
        null,
        null,
        null
      )?.use { c ->
        if (c.moveToFirst() && !c.isNull(0)) {
          return c.getLong(0).coerceAtLeast(0L)
        }
      }
      return queryFallbackFileSize(rootUri)
    }

    val totalBytes = AtomicLong(0L)
    val error = AtomicReference<Throwable?>(null)
    val visitedIds = ConcurrentHashMap.newKeySet<String>()
    visitedIds.add(DocumentsContract.getDocumentId(rootUri))
    var currentLevel = listOf(rootUri)
    var pool: ExecutorService? = null

    fun scanDir(dirUri: Uri, nextLevel: ConcurrentLinkedQueue<Uri>) {
      if (_shutdown || error.get() != null) return
      val childUri = DocumentsContract.buildChildDocumentsUriUsingTree(
        dirUri,
        DocumentsContract.getDocumentId(dirUri)
      )
      val cursor = resolver.query(
        childUri,
        arrayOf(
          DocumentsContract.Document.COLUMN_DOCUMENT_ID,
          DocumentsContract.Document.COLUMN_MIME_TYPE,
          DocumentsContract.Document.COLUMN_SIZE
        ),
        null,
        null,
        null
      ) ?: throw IOException("Provider did not return children")
      cursor.use { c ->
        while (c.moveToNext()) {
          if (_shutdown || error.get() != null) return
          val mime = c.getString(1)
          if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
            val docId = c.getString(0) ?: throw IOException("Missing document ID")
            if (visitedIds.add(docId)) {
              nextLevel.add(DocumentsContract.buildDocumentUriUsingTree(dirUri, docId))
            }
          } else if (!c.isNull(2)) {
            totalBytes.addAndGet(c.getLong(2).coerceAtLeast(0L))
          } else {
            val docId = c.getString(0) ?: continue
            val fileUri = DocumentsContract.buildDocumentUriUsingTree(dirUri, docId)
            totalBytes.addAndGet(queryFallbackFileSize(fileUri))
          }
        }
      }
    }

    try {
      while (currentLevel.isNotEmpty() && !_shutdown && error.get() == null) {
        val nextLevel = ConcurrentLinkedQueue<Uri>()
        if (currentLevel.size == 1) {
          scanDir(currentLevel[0], nextLevel)
        } else {
          val workerCount = minOf(4, currentLevel.size)
          val executor = pool ?: Executors.newFixedThreadPool(4).also {
            pool = it
            _activeSizePools.add(it)
            if (_shutdown) it.shutdownNow()
          }
          if (_shutdown) break
          val workQueue = ConcurrentLinkedQueue(currentLevel)
          val latch = CountDownLatch(workerCount)
          for (i in 0 until workerCount) {
            executor.execute {
              try {
                while (!_shutdown && error.get() == null) {
                  val dir = workQueue.poll() ?: break
                  scanDir(dir, nextLevel)
                }
              } catch (e: Throwable) {
                error.compareAndSet(null, e)
              } finally {
                latch.countDown()
              }
            }
          }
          latch.await()
        }
        currentLevel = nextLevel.toList()
      }
    } finally {
      pool?.let {
        _activeSizePools.remove(it)
        it.shutdownNow()
      }
    }

    if (_shutdown) return null
    error.get()?.let { throw it }
    return totalBytes.get()
  }

  fun writeNewPage(parent: Int, name: String, bytes: ByteArray) {
    require(Regex("[0-9]+\\.[A-Za-z0-9]+").matches(name))
    val dir = getDocumentUri(parent) ?: throw IOException("Chapter directory is unavailable")
    val resolver = myContext.contentResolver
    val doc = createFile(dir, name) ?: throw IOException("Failed to create $name")
    _dirCache.invalidateDir(dir)
    try {
      val createdName = resolver.query(doc, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)?.use {
        if (it.moveToFirst()) it.getString(0) else null
      }
      if (createdName != name) throw IOException("Provider changed page name: $name")
      val output = resolver.openOutputStream(doc, "w") ?: throw IOException("Cannot open $name")
      output.use { it.write(bytes) }
    } catch (e: Throwable) {
      try { DocumentsContract.deleteDocument(resolver, doc) } catch (_: Exception) {}
      _dirCache.invalidateDir(dir)
      throw e
    }
  }

  fun startCopyToSaf(srcPath: String, dstSafPath: String, concurrency: Int): String {
    require(dstSafPath.startsWith(mediaTypePrefix))
    val dstRoot = resolve(dstSafPath.removePrefix(mediaTypePrefix))
      ?: throw IOException("Destination SAF path not found: $dstSafPath")
    val opId = _copySeq.incrementAndGet().toString()
    val job = CopyJob()
    _copyJobs[opId] = job
    val workers = concurrency.coerceIn(1, 8)
    Thread({
      try {
        val resolver = myContext.contentResolver
        val dirsToCreate = ArrayList<kotlin.Pair<String, String>>()
        val filesToCopy = ArrayList<CopyItem>()
        if (srcPath.startsWith(mediaTypePrefix)) {
          val srcRoot = resolve(srcPath.removePrefix(mediaTypePrefix))
            ?: throw IOException("Source SAF path not found: $srcPath")
          val queue = ArrayDeque<kotlin.Pair<Uri, String>>()
          queue.addLast(srcRoot to "")
          while (queue.isNotEmpty() && !job.cancelled.get()) {
            val (dirUri, rel) = queue.removeFirst()
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(
              dirUri, DocumentsContract.getDocumentId(dirUri))
            val cursor = resolver.query(children, arrayOf(
              DocumentsContract.Document.COLUMN_DOCUMENT_ID,
              DocumentsContract.Document.COLUMN_DISPLAY_NAME,
              DocumentsContract.Document.COLUMN_MIME_TYPE,
              DocumentsContract.Document.COLUMN_SIZE
            ), null, null, null) ?: throw IOException("Provider did not return children")
            cursor.use { c ->
              while (c.moveToNext() && !job.cancelled.get()) {
                val docId = c.getString(0) ?: throw IOException("Missing document ID during migration")
                val name = c.getString(1) ?: throw IOException("Missing document name during migration")
                val mime = c.getString(2)
                val size = if (c.isNull(3)) 0L else c.getLong(3)
                val childUri = DocumentsContract.buildDocumentUriUsingTree(dirUri, docId)
                if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                  dirsToCreate.add(rel to name)
                  val nextRel = if (rel.isEmpty()) name else "$rel/$name"
                  queue.addLast(childUri to nextRel)
                } else {
                  filesToCopy.add(CopyItem(null, childUri, rel, if (c.isNull(3)) null else size, name))
                  job.totalFiles.incrementAndGet()
                  job.totalBytes.addAndGet(size)
                }
              }
            }
          }
        } else {
          val srcRoot = File(srcPath)
          if (!srcRoot.exists() || !srcRoot.isDirectory) {
            throw IOException("Source directory does not exist: $srcPath")
          }
          val queue = ArrayDeque<kotlin.Pair<File, String>>()
          queue.addLast(srcRoot to "")
          while (queue.isNotEmpty() && !job.cancelled.get()) {
            val (dir, rel) = queue.removeFirst()
            val children = dir.listFiles() ?: throw IOException("Failed to list ${dir.path}")
            for (f in children) {
              if (job.cancelled.get()) break
              if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O &&
                java.nio.file.Files.isSymbolicLink(f.toPath())) {
                throw IOException("Refusing to copy a symbolic link")
              }
              if (f.isDirectory) {
                dirsToCreate.add(rel to f.name)
                val nextRel = if (rel.isEmpty()) f.name else "$rel/${f.name}"
                queue.addLast(f to nextRel)
              } else if (f.isFile) {
                filesToCopy.add(CopyItem(f, null, rel, f.length(), f.name))
                job.totalFiles.incrementAndGet()
                job.totalBytes.addAndGet(f.length())
              }
            }
          }
        }
        job.scanning.set(false)
        if (job.cancelled.get()) return@Thread

        val dirUris = HashMap<String, Uri>()
        dirUris[""] = dstRoot
        try {
          for ((parentRel, name) in dirsToCreate) {
            if (job.cancelled.get()) return@Thread
            val parentUri = dirUris[parentRel]!!
            val created = child(parentUri, name, refreshOnMiss = false) ?: run {
              val newDir = createDir(parentUri, name)
                ?: throw IOException("Failed to create directory: $name")
              _dirCache.invalidateDir(parentUri)
              newDir
            }
            val childRel = if (parentRel.isEmpty()) name else "$parentRel/$name"
            dirUris[childRel] = created
          }
          if (filesToCopy.isEmpty()) return@Thread

          val actualWorkers = minOf(workers, filesToCopy.size)
          val pool = Executors.newFixedThreadPool(actualWorkers)
          val workQueue = ConcurrentLinkedQueue(filesToCopy)
          val latch = CountDownLatch(actualWorkers)
          for (w in 0 until actualWorkers) {
            pool.execute {
              val buffer = ByteArray(256 * 1024)
              try {
                while (!job.cancelled.get() && job.error.get() == null) {
                  val item = workQueue.poll() ?: break
                  val parentUri = dirUris[item.parentRel]!!
                  val dstDoc = createFile(parentUri, item.name, "application/octet-stream")
                    ?: throw IOException("Failed to create file: ${item.name}")
                  _dirCache.invalidateDir(parentUri)
                  try {
                    val input = if (item.localFile != null) {
                      FileInputStream(item.localFile)
                    } else {
                      resolver.openInputStream(item.srcUri!!)
                        ?: throw IOException("Failed to open source: ${item.name}")
                    }
                    input.use { ins ->
                      val out = try {
                        resolver.openOutputStream(dstDoc, "wt")
                      } catch (_: UnsupportedOperationException) {
                        null
                      } ?: resolver.openOutputStream(dstDoc)
                        ?: throw IOException("Failed to open destination: ${item.name}")
                      out.use { outs ->
                        var copied = 0L
                        while (true) {
                          if (job.cancelled.get()) {
                            throw java.util.concurrent.CancellationException("Copy cancelled")
                          }
                          val n = ins.read(buffer)
                          if (n <= 0) break
                          outs.write(buffer, 0, n)
                          copied += n
                          job.completedBytes.addAndGet(n.toLong())
                        }
                        if (item.expectedSize != null && copied != item.expectedSize) throw IOException("Incomplete source: ${item.name}")
                        outs.flush()
                      }
                    }
                    job.completedFiles.incrementAndGet()
                  } catch (e: Throwable) {
                    try { DocumentsContract.deleteDocument(resolver, dstDoc) } catch (_: Exception) {}
                    _dirCache.invalidateDir(parentUri)
                    throw e
                  }
                }
              } catch (e: Throwable) {
                if (e !is java.util.concurrent.CancellationException) {
                  job.error.compareAndSet(null, e.message ?: e.toString())
                  job.cancelled.set(true)
                }
              } finally {
                latch.countDown()
              }
            }
          }
          latch.await()
          pool.shutdown()
        } finally {
          for (dirUri in dirUris.values) {
            _dirCache.invalidateDir(dirUri)
          }
        }
      } catch (e: Throwable) {
        job.scanning.set(false)
        job.error.compareAndSet(null, e.message ?: e.toString())
      } finally {
        job.scanning.set(false)
        job.done.set(true)
      }
    }, "saf-copy-$opId").start()
    return opId
  }

  fun copyStatus(opId: String): Map<String, Any?> {
    val job = _copyJobs[opId] ?: throw IllegalArgumentException("Unknown copy job: $opId")
    val isDone = job.done.get()
    val result = mapOf(
      "totalFiles" to job.totalFiles.get(),
      "totalBytes" to job.totalBytes.get(),
      "completedFiles" to job.completedFiles.get(),
      "completedBytes" to job.completedBytes.get(),
      "scanning" to job.scanning.get(),
      "done" to isDone,
      "cancelled" to job.cancelled.get(),
      "error" to job.error.get()
    )
    if (isDone) {
      _copyJobs.remove(opId)
    }
    return result
  }

  fun cancelCopy(opId: String) {
    _copyJobs[opId]?.cancelled?.set(true)
  }

  private fun queryStatJson(uri: Uri): String? {
    myContext.contentResolver.query(uri, arrayOf(
      DocumentsContract.Document.COLUMN_MIME_TYPE,
      DocumentsContract.Document.COLUMN_SIZE,
      DocumentsContract.Document.COLUMN_LAST_MODIFIED), null, null, null)?.use { c ->
      if (c.moveToFirst()) return org.json.JSONObject().put("directory", c.getString(0) == DocumentsContract.Document.MIME_TYPE_DIR)
        .put("size", if(c.isNull(1)) 0L else c.getLong(1))
        .put("modified", if(c.isNull(2)) 0L else c.getLong(2)).toString()
    }
    return null
  }

  private fun refreshStaleEntry(
    descriptor: Int,
    meta: HandleSnapshot,
    updateHandle: Boolean,
  ): Uri? {
    val parent = meta.parentUri ?: return null
    val name = meta.name ?: return null
    _dirCache.invalidateDir(parent)
    val refreshed = try {
      loadChildren(parent)[name]
    } catch (_: Exception) {
      null
    } ?: return null
    if (updateHandle && refreshed.uri != meta.uri) {
      updateHandleUri(descriptor, meta.uri, refreshed.uri, refreshed.isDir)
    }
    return refreshed.uri
  }

  @Keep
  fun statDoc(descriptor: Int): String? {
    val meta = getHandleSnapshot(descriptor) ?: return null
    try {
      queryStatJson(meta.uri)?.let { return it }
    } catch (_: java.io.FileNotFoundException) {
      val refreshedUri = refreshStaleEntry(descriptor, meta, updateHandle = false) ?: return null
      return try {
        queryStatJson(refreshedUri)
      } catch (_: Exception) { null }
    } catch (_: IllegalArgumentException) {
      val refreshedUri = refreshStaleEntry(descriptor, meta, updateHandle = false) ?: return null
      return try {
        queryStatJson(refreshedUri)
      } catch (_: Exception) { null }
    } catch (_: Exception) {
      return null
    }
    val refreshedUri = refreshStaleEntry(descriptor, meta, updateHandle = false) ?: return null
    return try {
      queryStatJson(refreshedUri)
    } catch (_: Exception) { null }
  }

  //document descriptor:
  //>0: normal documentfile
  // 0: root document
  //-1: invalid document
  //-2: document cache invalid(need refresh your descriptor)
  //-3: this file is accessible through direct path
  enum class SpecialDescriptors(val id: Int) {
    DOC_ROOT(0),
    DOC_INVALID(-1),
    DOC_CACHE_MISS(-2),
    DOC_NORMAL(-3)
  }

  @Synchronized
  private fun getDocumentUri(descriptor: Int): Uri? {
    return _handles.getOrDefault(descriptor, null)?.uri
  }

  @Synchronized
  private fun getHandleSnapshot(descriptor: Int): HandleSnapshot? {
    val existing = _handles[descriptor] ?: return null
    return HandleSnapshot(existing.uri, existing.parentUri, existing.name, existing.isDir)
  }

  @Synchronized
  private fun updateHandleUri(descriptor: Int, oldUri: Uri, newUri: Uri, isDir: Boolean?): Boolean {
    val existing = _handles[descriptor] ?: return false
    if (existing.uri != oldUri) return false
    val occupier = _uriHandles[newUri]
    if (occupier != null && occupier != descriptor) {
      return false
    }
    if (_uriHandles[oldUri] == descriptor) {
      _uriHandles.remove(oldUri)
    }
    existing.uri = newUri
    if (isDir != null) existing.isDir = isDir
    _uriHandles[newUri] = descriptor
    return true
  }

  @Synchronized
  private fun setDocumentUri(
    doc: Uri,
    parentUri: Uri? = null,
    name: String? = null,
    isDir: Boolean? = null,
  ): Int {
    _uriHandles[doc]?.let { existing ->
      val entry = _handles[existing]!!
      entry.refCount++
      if (entry.parentUri == null && parentUri != null) entry.parentUri = parentUri
      if (entry.name == null && name != null) entry.name = name
      if (entry.isDir == null && isDir != null) entry.isDir = isDir
      return existing
    }
    do { nextHandle = if (nextHandle == Int.MAX_VALUE) 1 else nextHandle + 1 } while (_handles.containsKey(nextHandle))
    val descriptor = nextHandle
    _handles[descriptor] = RefCountUri(doc, parentUri, name, isDir)
    _uriHandles[doc] = descriptor
    return descriptor
  }

  @Keep
  @Synchronized
  fun deleteDocumentUri(descriptor: Int) {
    if (_handles.containsKey(descriptor)) {
      val r = --_handles[descriptor]!!.refCount;
      if (r == 0) {
        _uriHandles.remove(_handles[descriptor]!!.uri)
        _handles.remove(descriptor)
      }
    }
  }

  private fun existsUri(uri: Uri): Boolean {
    try {
      myContext.contentResolver.query(
        uri,
        arrayOf<String>(
          DocumentsContract.Document.COLUMN_DOCUMENT_ID
        ),
        null,
        null,
        null
      )?.use { c ->
        return c.count > 0
      }
    } catch (e: Exception) {
      return false
    }
    return false
  }

  private fun createDir(uri: Uri, name: String): Uri? {
    return createFile(uri, name, DocumentsContract.Document.MIME_TYPE_DIR)
  }

  private fun createFile(uri: Uri, name: String, type: String = "application/octet-stream"): Uri? {
    return DocumentsContract.createDocument(myContext.contentResolver, uri, type, name)
  }

  private fun getUriMime(uri: Uri): String {
    myContext.contentResolver.query(
      uri,
      arrayOf<String>(
        DocumentsContract.Document.COLUMN_MIME_TYPE
      ),
      null,
      null,
      null
    )?.use { c ->
      if (c.moveToFirst()) {
        return c.getString(0)
      }
      return ""
    }
    return ""
  }

  private fun geturiFileSize(uri: Uri): Int {
    myContext.contentResolver.query(
      uri,
      arrayOf<String>(
        DocumentsContract.Document.COLUMN_SIZE
      ),
      null,
      null,
      null
    )?.use { c ->
      return if (c.moveToFirst()) c.getInt(0) else 0
    }
    return 0
  }

  private fun getDirChildrenCount(uri: Uri): Int {
    val childUri =
      DocumentsContract.buildChildDocumentsUriUsingTree(uri, DocumentsContract.getDocumentId(uri))
    myContext.contentResolver.query(
      childUri,
      arrayOf<String>(
        DocumentsContract.Document.COLUMN_DOCUMENT_ID
      ),
      null,
      null,
      null
    )?.use { c ->
      return c.count
    }
    return 0
  }

  private fun isUriFile(uri: Uri): Boolean {
    val mime = getUriMime(uri)
    return !(DocumentsContract.Document.MIME_TYPE_DIR == mime || mime.isEmpty())
  }

  private fun isUriDir(uri: Uri): Boolean {
    return getUriMime(uri) == DocumentsContract.Document.MIME_TYPE_DIR
  }

  private external fun setupNativeProxy()
  private external fun destroyNativeProxy()

  fun init() {
    System.loadLibrary("flutter-saf")
    setupNativeProxy()
    val permissions = myContext.contentResolver.persistedUriPermissions
    for (p in permissions) {
      updateRoot(p.uri)
    }
  }

  fun shutdown() {
    _shutdown = true
    _activeSizePools.forEach { it.shutdownNow() }
    _activeSizePools.clear()
    _copyJobs.values.forEach { it.cancelled.set(true) }
    _copyJobs.clear()
    _handles.clear()
    _uriHandles.clear()
    _dirCache.clear()
    _roots.clear()
    destroyNativeProxy()
  }

  fun listRoots(): ArrayList<ArrayList<String>> {
    val ret = ArrayList<ArrayList<String>>();
    val dirs = ArrayList<String>();
    val uris = ArrayList<String>();

    for (k in _roots.keys) {
      dirs.add(k)
      uris.add(_roots[k]?.path ?: k)
    }
    ret.add(dirs)
    ret.add(uris)
    return ret
  }

  fun removeRootUri(path: String) {
    val takeFlags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
    myContext.contentResolver.releasePersistableUriPermission(_roots[path]!!, takeFlags)
  }

  fun handleIntentResult(resultCode: Int, data: Intent?):ArrayList<String>? {
    if(resultCode != RESULT_OK) {
      return null
    }
    val pickedDirectoryUri = data?.data ?: return null

    myContext.contentResolver.takePersistableUriPermission(pickedDirectoryUri,
      Intent.FLAG_GRANT_READ_URI_PERMISSION
              or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)

    val rootID = updateRoot(pickedDirectoryUri)

    val root = "$mediaTypePrefix$rootID"
    val info = ArrayList<String>()
    info.add(root)
    info.add(onOpenPath(root).toString())

    return info
  }

  private fun updateRoot(uri: Uri): String {
    val id = "tree:" + android.util.Base64.encodeToString(uri.toString().toByteArray(Charsets.UTF_8),
      android.util.Base64.URL_SAFE or android.util.Base64.NO_WRAP or android.util.Base64.NO_PADDING)
    _roots[id] = uri
    // Retain old local-storage paths; new paths include the authority and tree URI.
    if (uri.authority == "com.android.externalstorage.documents") {
      _roots[DocumentsContract.getTreeDocumentId(uri)] = uri
    }
    return id
  }

  //Handle
  //Path is like $mediaPrefixprimary:comic/bar/foo/text.png
  //                        | treedoc.id |  normalPath
  //root directory's descriptor will be nothing
  //Cache DocumentFile to gain better performance
  //both dir and file uses this function
  @Keep
  fun onOpenPath(p: String): Int {
    if (!p.startsWith(mediaTypePrefix)) {
      return SpecialDescriptors.DOC_NORMAL.id
    }

    val path = p.substring(mediaTypePrefix.length)

    if (path == "") {
      return SpecialDescriptors.DOC_ROOT.id
    }

    try {
      val target = resolveNode(path) ?: return SpecialDescriptors.DOC_INVALID.id
      if (target.parentUri == null && !existsUri(target.uri)) {
        return SpecialDescriptors.DOC_INVALID.id
      }
      return setDocumentUri(target.uri, target.parentUri, target.name, target.isDir)
    } catch (e1: Exception) {
      return SpecialDescriptors.DOC_INVALID.id
    }
  }

  @Keep
  fun getParent(descriptor: Int): Int {
    if(descriptor > 0) {
      val df = getDocumentUri(descriptor) ?: return SpecialDescriptors.DOC_CACHE_MISS.id

      val pf = DocumentFile.fromTreeUri(myContext, df)?.parentFile
        ?: return SpecialDescriptors.DOC_ROOT.id//root
      return setDocumentUri(pf.uri)
    }
    return SpecialDescriptors.DOC_INVALID.id
  }

  @Keep
  @JvmOverloads
  fun createDirectory(
    p: String,
    recursive: Boolean,
    isFile: Boolean = false,
    type: String = "application/octet-stream"
  ): Int {
    //root directory can't create new directory

    if (!p.startsWith(mediaTypePrefix)) {
      return SpecialDescriptors.DOC_NORMAL.id
    }

    val path = p.substring(mediaTypePrefix.length)

    if (path.isEmpty()) {
      return SpecialDescriptors.DOC_INVALID.id
    }

    return try {
      val target = resolveNode(path, true, recursive, isFile, type)
        ?: return SpecialDescriptors.DOC_INVALID.id
      setDocumentUri(target.uri, target.parentUri, target.name, target.isDir)
    } catch (_: Exception) { SpecialDescriptors.DOC_INVALID.id }
  }

  fun _list(root: Uri): Pair<Pair<String, IntArray>, Pair<String, IntArray>>? {
    try {
      val rootExpectedVersion = _dirCache.currentVersion(root)
      val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(
        root,
        DocumentsContract.getDocumentId(root)
      )
      myContext.contentResolver.query(
        childrenUri,
        arrayOf(
          DocumentsContract.Document.COLUMN_DISPLAY_NAME,
          DocumentsContract.Document.COLUMN_MIME_TYPE,
          DocumentsContract.Document.COLUMN_DOCUMENT_ID,
        ),
        null,
        null,
        null
      )?.use { q ->
        val dirList = StringBuilder()
        val fileList = StringBuilder()
        val dirDescriptors = ArrayList<Int>()
        val fileDescriptors = ArrayList<Int>()
        val cacheEntries = HashMap<String, SafDirectoryCache.ChildNode<Uri>>()
        var completeListing = true
        while (q.moveToNext()) {
          val name = q.getString(0)
          if (name.isNullOrEmpty() || name == "." || name == ".." || name.contains("/")) throw java.io.IOException("Invalid document name")
          val mime = q.getString(1)
          val docId = q.getString(2)
          if (docId == null) {
            completeListing = false
            continue
          }
          val childUri = DocumentsContract.buildDocumentUriUsingTree(root, docId)
          if (mime.equals(DocumentsContract.Document.MIME_TYPE_DIR)) {
            cacheEntries[name] = SafDirectoryCache.ChildNode(childUri, true)
            dirList.append("${Uri.encode(name)}|")
            dirDescriptors.add(setDocumentUri(childUri, root, name, true))
          } else {
            cacheEntries[name] = SafDirectoryCache.ChildNode(childUri, false)
            fileList.append("${Uri.encode(name)}|")
            fileDescriptors.add(setDocumentUri(childUri, root, name, false))
          }
        }
        if (completeListing) {
          _dirCache.putListingIfCurrent(root, rootExpectedVersion, cacheEntries)
        }
        if (dirList.lastIndex != -1) {
          dirList.deleteCharAt(dirList.lastIndex)
        }
        if (fileList.lastIndex != -1) {
          fileList.deleteCharAt(fileList.lastIndex)
        }
        return Pair(
          Pair(dirList.toString(), dirDescriptors.toIntArray()),
          Pair(fileList.toString(), fileDescriptors.toIntArray())
        )
      }
    } catch (e: Exception) {
      return null
    }
    return null
  }

  @Keep
  fun listDirectory(descriptor: Int): Pair<Pair<String, IntArray>, Pair<String, IntArray>>? {
    if (descriptor == SpecialDescriptors.DOC_ROOT.id) {
      //root directory, list all authorized directories
      return Pair(
        Pair(
          java.lang.String.join("|", _roots.keys.map { Uri.encode(it) }),
          _roots.values.map { v -> setDocumentUri(DocumentsContract.buildDocumentUriUsingTree(v, DocumentsContract.getTreeDocumentId(v))) }.toIntArray()
        ), Pair("", intArrayOf())
      )
    }

    if (descriptor < 0) {
      return null
    }
    try {
      val root = getDocumentUri(descriptor)
      if (root != null) {
        return _list(root)
      }
      return null
    } catch (e: SecurityException) {
      return null
    }
  }

  // 0 root dir(currently can't copy)
  //-1 invalid source dir
  //-2 cache miss
  //-3 success but dest is a normal dir
  //-4 dest is a file
  //-5 dest is not an empty folder
  //-6 copy process was interrupted
  @Keep
  fun renameDirectory(descriptor: Int, newPath: String): Int {
    try {
    if(descriptor <= 0) {
      return descriptor
    }

    val src = getDocumentUri(descriptor) ?: return -2
    var dstInfo = onOpenPath(newPath)
    val dstFile: Uri
    if (dstInfo == SpecialDescriptors.DOC_NORMAL.id) {

      dstFile = File(newPath).toUri()

    } else if (dstInfo == SpecialDescriptors.DOC_INVALID.id) {

      dstInfo = createDirectory(newPath, true)
      dstFile = getDocumentUri(dstInfo)!!

    } else {
      dstFile = getDocumentUri(dstInfo)!!
      if (isUriFile(dstFile)) {
        return -4
      }
      if (isUriDir(dstFile) && getDirChildrenCount(dstFile) > 0) {
        return -5
      }
    }

    //no error
    var flag = true

    fun copyDir(src: Uri, dst: Uri) {
      val srcChild =
        DocumentsContract.buildChildDocumentsUriUsingTree(src, DocumentsContract.getDocumentId(src))
      myContext.contentResolver.query(
        srcChild,
        arrayOf<String>(
          DocumentsContract.Document.COLUMN_DISPLAY_NAME,
          DocumentsContract.Document.COLUMN_MIME_TYPE,
          DocumentsContract.Document.COLUMN_DOCUMENT_ID
        ),
        null,
        null,
        null
      )?.use { c ->
          while (c.moveToNext()) {
            val sf = DocumentsContract.buildDocumentUriUsingTree(src, c.getString(2))
            if (isUriFile(sf)) {
              val sft = c.getString(1).ifEmpty { "application/octet-stream" }
              val df = createFile(dst, c.getString(0), sft)
              val sfs = myContext.contentResolver.openInputStream(sf)!!
              val dfs = myContext.contentResolver.openOutputStream(df!!)!!
              sfs.copyTo(dfs)
              dfs.close()
              sfs.close()
            } else {
              val dd = createDir(dst, c.getString(0))!!
              copyDir(sf, dd)
            }
          }
      }
    }

    try {
      //DocumentsContract.copyDocument(myContext.contentResolver, src, dstFile)
      copyDir(src, dstFile)
    } catch (e : Exception) {
      flag = false
    }

    if(flag) {
      DocumentsContract.deleteDocument(myContext.contentResolver, src)
      _dirCache.clear()
      return dstInfo
    } else {
      DocumentsContract.deleteDocument(myContext.contentResolver, dstFile)
      _dirCache.clear()
      return -6
    }
    } catch (_: Exception) { return -6 }
  }

  // 0 root dir(currently can't copy)
  //-1 invalid source dir
  //-2 cache miss
  //-3 success but dest is a normal file
  //-4 dest is present
  //-5 copy process was interrupted
  @Keep
  fun renameFile(descriptor: Int, newPath: String, copy: Boolean): Int {
    try {
    if(descriptor <= 0) {
      return descriptor
    }

    val src = getDocumentUri(descriptor) ?: return -2
    var dstInfo = onOpenPath(newPath)
    val dstFile: Uri
    if (dstInfo == SpecialDescriptors.DOC_NORMAL.id) {
      dstFile = File(newPath).toUri()
    } else if (dstInfo == SpecialDescriptors.DOC_INVALID.id) {
      dstInfo = createDirectory(
        newPath,
        recursive = true,
        isFile = true,
        type = getUriMime(src).ifEmpty { "application/octet-stream" })
      dstFile = getDocumentUri(dstInfo)!!
    } else {
      return -4
    }

    //no error
    var flag = true

    try {
      myContext.contentResolver.openInputStream(src)!!.use { input ->
        myContext.contentResolver.openOutputStream(dstFile)!!.use { output -> input.copyTo(output) }
      }
    } catch (e : Exception) {
      flag = false
    }

    if(flag) {
      if(!copy) {
        DocumentsContract.deleteDocument(myContext.contentResolver, src)
        getHandleSnapshot(descriptor)?.parentUri?.let { _dirCache.invalidateDir(it) }
      }
      getHandleSnapshot(dstInfo)?.parentUri?.let { _dirCache.invalidateDir(it) }
      return dstInfo
    } else {
      DocumentsContract.deleteDocument(myContext.contentResolver, dstFile)
      getHandleSnapshot(dstInfo)?.parentUri?.let { _dirCache.invalidateDir(it) }
      return -5
    }
    } catch (_: Exception) { return -5 }
  }

  // 0 success
  //-1 cannot delete root or invalid folder
  //-2 cache miss(impossible)
  //-3 directory is not empty but recursive is false
  @Keep
  fun deleteDir(descriptor: Int, recursive: Boolean): Int {
    if(descriptor <= 0) {
      return -1
    }
    return try {
    val root = getDocumentUri(descriptor) ?: return -2

    if (!recursive && getDirChildrenCount(root) > 0) {
      return -3
    }
    if (!DocumentsContract.deleteDocument(myContext.contentResolver, root)) {
      return -1
    }
    _dirCache.clear()
    0
    } catch (_: Exception) { -1 }
  }

  @Keep
  fun deleteFile(descriptor: Int): Int {
    if(descriptor <= 0) {
      return -1
    }
    return try {
    val root = getDocumentUri(descriptor) ?: return -2
    if (!DocumentsContract.deleteDocument(myContext.contentResolver, root)) {
      return -1
    }
    getHandleSnapshot(descriptor)?.parentUri?.let { _dirCache.invalidateDir(it) }
    0
    } catch (_: Exception) { -1 }
  }

  @Keep
  fun getFileSize(descriptor: Int): Int {
    if(descriptor <= 0) {
      return 0
    }
    val doc = getDocumentUri(descriptor) ?: return 0
    return try { if (isUriFile(doc)) geturiFileSize(doc) else 0 } catch (_: Exception) { -1 }
  }

  private fun openDescriptor(doc: Uri, mode: String): android.os.ParcelFileDescriptor? {
    return try {
      myContext.contentResolver.openFileDescriptor(doc, mode)
    } catch (e: UnsupportedOperationException) {
      // Cloud providers (including webdav-provider) may only expose write-only
      // handles. Keep native/read-write support when it is available.
      if (mode != "rwt") throw e
      myContext.contentResolver.openFileDescriptor(doc, "wt")
    }
  }

  private fun retryOpen(descriptor: Int, meta: HandleSnapshot, mode: String): Int {
    val refreshedUri = if (mode == "r") {
      refreshStaleEntry(descriptor, meta, updateHandle = true)
    } else {
      meta.parentUri?.let { _dirCache.invalidateDir(it) }
      null
    } ?: return -1
    return try {
      openDescriptor(refreshedUri, mode)?.detachFd() ?: -2
    } catch (_: java.io.FileNotFoundException) {
      -1
    } catch (_: Exception) {
      -2
    }
  }

  //returning a descriptor to cpp or an error code
  //-1 file not exist
  //-2 permission denied
  //-3 unknown error
  @Keep
  fun fopen(descriptor: Int, mode: String): Int {
    if (descriptor <= 0) {
      return -1
    }
    val meta = getHandleSnapshot(descriptor) ?: return -1
    return try {
      openDescriptor(meta.uri, mode)?.detachFd() ?: -2
    } catch (_: java.io.FileNotFoundException) {
      retryOpen(descriptor, meta, mode)
    } catch (_: IllegalArgumentException) {
      retryOpen(descriptor, meta, mode)
    } catch (_: Exception) {
      -2
    }
  }
}
