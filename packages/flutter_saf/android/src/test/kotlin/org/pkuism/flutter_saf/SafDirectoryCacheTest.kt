package org.pkuism.flutter_saf

import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicReference
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class SafDirectoryCacheTest {
  private fun file(uri: String) = SafDirectoryCache.ChildNode(uri, isDir = false)
  private fun dir(uri: String) = SafDirectoryCache.ChildNode(uri, isDir = true)

  @Test
  fun putListingAndGetChild_returnsExpectedMetadata() {
    val cache = SafDirectoryCache<String>()
    cache.putListing(
      "root",
      mapOf(
        "001.jpg" to file("root/001.jpg"),
        "chapter1" to dir("root/chapter1"),
      ),
    )

    assertTrue(cache.hasListing("root"))
    val img = cache.getChild("root", "001.jpg")
    assertNotNull(img)
    assertEquals("root/001.jpg", img.uri)
    assertFalse(img.isDir)

    val ch = cache.getChild("root", "chapter1")
    assertNotNull(ch)
    assertTrue(ch.isDir)
    assertNull(cache.getChild("root", "missing.jpg"))
    assertEquals(1, cache.cachedDirCount())
    assertEquals(2, cache.cachedEntryCount())
  }

  @Test
  fun lruEviction_enforcesMaxDirsAndAccessOrder() {
    val cache = SafDirectoryCache<String>(maxDirs = 2, maxTotalEntries = 100)
    cache.putListing("d1", mapOf("a" to file("d1/a")))
    cache.putListing("d2", mapOf("b" to file("d2/b")))
    // Touch d1 so d2 becomes eldest.
    assertNotNull(cache.getChild("d1", "a"))
    cache.putListing("d3", mapOf("c" to file("d3/c")))

    assertTrue(cache.hasListing("d1"))
    assertFalse(cache.hasListing("d2"))
    assertTrue(cache.hasListing("d3"))
    assertEquals(2, cache.cachedDirCount())
    assertEquals(2, cache.cachedEntryCount())
  }

  @Test
  fun lruEviction_enforcesMaxTotalEntriesAndSkipsOversizedSingleDir() {
    val cache = SafDirectoryCache<String>(maxDirs = 10, maxTotalEntries = 3)
    cache.putListing("d1", mapOf("1" to file("1"), "2" to file("2")))
    cache.putListing("d2", mapOf("3" to file("3"), "4" to file("4")))

    assertFalse(cache.hasListing("d1"))
    assertTrue(cache.hasListing("d2"))
    assertEquals(2, cache.cachedEntryCount())

    cache.putListing(
      "huge",
      mapOf("a" to file("a"), "b" to file("b"), "c" to file("c"), "d" to file("d")),
    )
    assertFalse(cache.hasListing("huge"))
    assertTrue(cache.hasListing("d2"))
  }

  @Test
  fun invalidateSubtree_removesRootAndCachedDescendantsOnly() {
    val cache = SafDirectoryCache<String>()
    cache.putListing("root", mapOf("a" to dir("a"), "b" to dir("b")))
    cache.putListing("a", mapOf("sub" to dir("a/sub")))
    cache.putListing("a/sub", mapOf("001.jpg" to file("a/sub/001.jpg")))
    cache.putListing("b", mapOf("001.jpg" to file("b/001.jpg")))

    cache.invalidateSubtree("a")

    assertTrue(cache.hasListing("root"))
    assertFalse(cache.hasListing("a"))
    assertFalse(cache.hasListing("a/sub"))
    assertTrue(cache.hasListing("b"))
  }

  @Test
  fun replaceListing_updatesEntryCountAccurately() {
    val cache = SafDirectoryCache<String>()
    cache.putListing("d1", mapOf("a" to file("1"), "b" to file("2"), "c" to file("3")))
    assertEquals(3, cache.cachedEntryCount())
    cache.putListing("d1", mapOf("a" to file("1")))
    assertEquals(1, cache.cachedEntryCount())
    cache.invalidateDir("d1")
    assertEquals(0, cache.cachedEntryCount())
  }

  @Test
  fun concurrentReadWriteAndInvalidate_isThreadSafe() {
    val cache = SafDirectoryCache<String>(maxDirs = 16, maxTotalEntries = 500)
    val workers = 4
    val pool = Executors.newFixedThreadPool(workers)
    val latch = CountDownLatch(workers)
    val error = AtomicReference<Throwable?>(null)
    try {
      for (w in 0 until workers) {
        pool.execute {
          try {
            for (i in 0 until 200) {
              val key = "dir-${(i + w) % 20}"
              cache.putListing(key, mapOf("p1" to file("$key/p1"), "sub" to dir("$key/sub")))
              cache.getChild(key, "p1")
              if (i % 7 == 0) cache.invalidateSubtree(key)
            }
          } catch (t: Throwable) {
            error.compareAndSet(null, t)
          } finally {
            latch.countDown()
          }
        }
      }
      latch.await()
    } finally {
      pool.shutdownNow()
    }
    assertNull(error.get())
  }

  @Test
  fun putListingIfCurrent_rejectsStaleScanAfterInvalidationOrClear() {
    val cache = SafDirectoryCache<String>()
    val v0 = cache.currentVersion("d1")
    cache.invalidateDir("d1")
    assertFalse(cache.putListingIfCurrent("d1", v0, mapOf("stale.jpg" to file("s"))))
    assertFalse(cache.hasListing("d1"))

    val v1 = cache.currentVersion("d1")
    assertTrue(cache.putListingIfCurrent("d1", v1, mapOf("fresh.jpg" to file("f"))))
    assertEquals("f", cache.getChild("d1", "fresh.jpg")?.uri)

    val v2 = cache.currentVersion("d1")
    cache.clear()
    assertFalse(cache.putListingIfCurrent("d1", v2, mapOf("afterClear.jpg" to file("c"))))
    assertFalse(cache.hasListing("d1"))
  }
}
