package org.pkuism.flutter_saf

/**
 * Thread-safe bounded LRU cache mapping a directory key to its child entries.
 *
 * Generic over key type [K] so unit tests can run on the JVM without Android
 * `Uri` stubs while production code uses `android.net.Uri`.
 */
internal class SafDirectoryCache<K : Any>(
  private val maxDirs: Int = DEFAULT_MAX_DIRS,
  private val maxTotalEntries: Int = DEFAULT_MAX_TOTAL_ENTRIES,
) {
  data class ChildNode<K : Any>(
    val uri: K,
    val isDir: Boolean,
  )

  private class DirSnapshot<K : Any>(
    val entries: Map<String, ChildNode<K>>,
  )

  private val snapshots = object : LinkedHashMap<K, DirSnapshot<K>>(16, 0.75f, true) {}
  private val dirVersions = HashMap<K, Long>()
  private var globalVersion = 0L
  private var totalEntries = 0

  @Synchronized
  fun currentVersion(dirKey: K): Long = (globalVersion shl 32) or ((dirVersions[dirKey] ?: 0L) and 0xFFFF_FFFFL)

  @Synchronized
  fun putListing(dirKey: K, children: Map<String, ChildNode<K>>) {
    bumpDirVersion(dirKey)
    replaceSnapshot(dirKey, children)
  }

  /**
   * Stores [children] only if no invalidation or newer listing occurred for
   * [dirKey] since [expectedVersion] was captured. Returns true when stored.
   */
  @Synchronized
  fun putListingIfCurrent(
    dirKey: K,
    expectedVersion: Long,
    children: Map<String, ChildNode<K>>,
  ): Boolean {
    if (currentVersion(dirKey) != expectedVersion) return false
    bumpDirVersion(dirKey)
    replaceSnapshot(dirKey, children)
    return true
  }

  private fun replaceSnapshot(dirKey: K, children: Map<String, ChildNode<K>>) {
    removeSnapshot(dirKey)
    if (maxDirs <= 0 || maxTotalEntries <= 0 || children.size > maxTotalEntries) {
      return
    }
    snapshots[dirKey] = DirSnapshot(HashMap(children))
    totalEntries += children.size
    evictIfNeeded()
  }

  private fun bumpDirVersion(dirKey: K) {
    dirVersions[dirKey] = (dirVersions[dirKey] ?: 0L) + 1L
  }

  @Synchronized
  fun hasListing(dirKey: K): Boolean = snapshots.containsKey(dirKey)

  @Synchronized
  fun getChild(dirKey: K, name: String): ChildNode<K>? = snapshots[dirKey]?.entries?.get(name)

  @Synchronized
  fun invalidateDir(dirKey: K) {
    bumpDirVersion(dirKey)
    removeSnapshot(dirKey)
  }

  @Synchronized
  fun invalidateSubtree(rootKey: K) {
    val queue = ArrayDeque<K>()
    val visited = HashSet<K>()
    queue.addLast(rootKey)
    visited.add(rootKey)
    while (queue.isNotEmpty()) {
      val current = queue.removeFirst()
      bumpDirVersion(current)
      val removed = removeSnapshot(current) ?: continue
      for (child in removed.entries.values) {
        if (child.isDir && visited.add(child.uri)) {
          queue.addLast(child.uri)
        }
      }
    }
  }

  @Synchronized
  fun clear() {
    globalVersion++
    dirVersions.clear()
    snapshots.clear()
    totalEntries = 0
  }

  @Synchronized
  internal fun cachedDirCount(): Int = snapshots.size

  @Synchronized
  internal fun cachedEntryCount(): Int = totalEntries

  private fun removeSnapshot(dirKey: K): DirSnapshot<K>? {
    val removed = snapshots.remove(dirKey) ?: return null
    totalEntries -= removed.entries.size
    return removed
  }

  private fun evictIfNeeded() {
    val iterator = snapshots.entries.iterator()
    while (iterator.hasNext() && (snapshots.size > maxDirs || totalEntries > maxTotalEntries)) {
      val eldest = iterator.next()
      totalEntries -= eldest.value.entries.size
      iterator.remove()
    }
  }

  companion object {
    const val DEFAULT_MAX_DIRS = 128
    const val DEFAULT_MAX_TOTAL_ENTRIES = 30_000
  }
}
