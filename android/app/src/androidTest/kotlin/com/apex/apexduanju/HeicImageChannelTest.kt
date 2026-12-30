package com.apex.apexduanju

import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

@RunWith(AndroidJUnit4::class)
class HeicImageChannelTest {
    private class RecordingResult : MethodChannel.Result {
        val successes = Collections.synchronizedList(mutableListOf<Any?>())
        val errors = Collections.synchronizedList(mutableListOf<String>())
        val notImplementedCount = AtomicInteger(0)
        val latch = CountDownLatch(1)

        override fun success(result: Any?) {
            successes.add(result)
            latch.countDown()
        }

        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
            errors.add(errorCode)
            latch.countDown()
        }

        override fun notImplemented() {
            notImplementedCount.incrementAndGet()
            latch.countDown()
        }
    }

    @Test
    fun isHeicSupportedMatchesApiLevel() {
        val channel = HeicImageChannel()
        try {
            val result = RecordingResult()
            channel.handle(MethodCall("isHeicSupported", null), result)
            assertEquals(
                listOf<Any?>(Build.VERSION.SDK_INT >= Build.VERSION_CODES.P),
                result.successes,
            )
        } finally {
            channel.dispose()
        }
    }

    @Test
    fun unknownMethodReturnsNotImplemented() {
        val channel = HeicImageChannel()
        try {
            val result = RecordingResult()
            channel.handle(MethodCall("unknown", null), result)
            assertEquals(1, result.notImplementedCount.get())
            assertTrue(result.successes.isEmpty())
        } finally {
            channel.dispose()
        }
    }

    @Test
    fun decodeHeicWithEmptyPathReturnsNull() {
        val called = AtomicInteger(0)
        val channel = HeicImageChannel(
            decoder = { _, _ ->
                called.incrementAndGet()
                byteArrayOf(1)
            },
        )
        try {
            for (arguments in listOf<Any?>(null, mapOf("path" to ""))) {
                val result = RecordingResult()
                channel.handle(MethodCall("decodeHeic", arguments), result)
                assertEquals(listOf<Any?>(null), result.successes)
            }
            assertEquals(0, called.get())
        } finally {
            channel.dispose()
        }
    }

    @Test
    fun decodeHeicRespectsApiSupport() {
        val called = AtomicInteger(0)
        val channel = HeicImageChannel(
            executor = Executors.newSingleThreadExecutor(),
            decoder = { _, _ ->
                called.incrementAndGet()
                byteArrayOf(1, 2, 3)
            },
        )
        try {
            val result = RecordingResult()
            channel.handle(
                MethodCall("decodeHeic", mapOf("path" to "x", "targetWidth" to 64)),
                result,
            )
            assertTrue(result.latch.await(5, TimeUnit.SECONDS))
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
                assertEquals(0, called.get())
                assertEquals(listOf<Any?>(null), result.successes)
            } else {
                assertEquals(1, called.get())
                assertEquals(1, result.successes.size)
                assertArrayEquals(byteArrayOf(1, 2, 3), result.successes[0] as ByteArray)
            }
        } finally {
            channel.dispose()
        }
    }

    @Test
    fun decodeHeicPassesTargetWidthOrDefault() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return
        }
        val widths = Collections.synchronizedList(mutableListOf<Int>())
        val channel = HeicImageChannel(
            executor = Executors.newSingleThreadExecutor(),
            decoder = { _, width ->
                widths.add(width)
                byteArrayOf(1)
            },
        )
        try {
            val defaultResult = RecordingResult()
            channel.handle(MethodCall("decodeHeic", mapOf("path" to "x")), defaultResult)
            assertTrue(defaultResult.latch.await(5, TimeUnit.SECONDS))

            val explicitResult = RecordingResult()
            channel.handle(
                MethodCall("decodeHeic", mapOf("path" to "x", "targetWidth" to 128)),
                explicitResult,
            )
            assertTrue(explicitResult.latch.await(5, TimeUnit.SECONDS))
            assertEquals(listOf(HeicDecoder.DEFAULT_TARGET_WIDTH, 128), widths)
        } finally {
            channel.dispose()
        }
    }

    @Test
    fun decodeHeicReturnsNullWhenDecoderThrows() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return
        }
        val channel = HeicImageChannel(
            executor = Executors.newSingleThreadExecutor(),
            decoder = { _, _ -> throw IllegalStateException("boom") },
        )
        try {
            val result = RecordingResult()
            channel.handle(MethodCall("decodeHeic", mapOf("path" to "x")), result)
            assertTrue(result.latch.await(5, TimeUnit.SECONDS))
            assertEquals(listOf<Any?>(null), result.successes)
        } finally {
            channel.dispose()
        }
    }

    @Test
    fun decodeHeicReturnsNullWhenExecutorRejects() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return
        }
        val executor = Executors.newSingleThreadExecutor()
        executor.shutdownNow()
        val channel = HeicImageChannel(executor = executor)
        try {
            val result = RecordingResult()
            channel.handle(MethodCall("decodeHeic", mapOf("path" to "x")), result)
            assertEquals(listOf<Any?>(null), result.successes)
        } finally {
            channel.dispose()
        }
    }

    @Test
    fun disposeCompletesPendingResultOnce() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return
        }
        val started = CountDownLatch(1)
        val release = CountDownLatch(1)
        val executor = Executors.newSingleThreadExecutor()
        val channel = HeicImageChannel(
            executor = executor,
            decoder = { _, _ ->
                started.countDown()
                release.await()
                byteArrayOf(1)
            },
        )
        val result = RecordingResult()
        channel.handle(MethodCall("decodeHeic", mapOf("path" to "x")), result)
        assertTrue(started.await(5, TimeUnit.SECONDS))
        channel.dispose()
        assertEquals(listOf<Any?>(null), result.successes)
        release.countDown()
        assertTrue(executor.awaitTermination(5, TimeUnit.SECONDS))

        val barrier = CountDownLatch(1)
        Handler(Looper.getMainLooper()).post { barrier.countDown() }
        assertTrue(barrier.await(5, TimeUnit.SECONDS))
        assertEquals(listOf<Any?>(null), result.successes)
    }

    @Test
    fun handleAfterDisposeReturnsUnsupportedAndNull() {
        val channel = HeicImageChannel()
        channel.dispose()

        val supported = RecordingResult()
        channel.handle(MethodCall("isHeicSupported", null), supported)
        assertEquals(listOf<Any?>(false), supported.successes)

        val decoded = RecordingResult()
        channel.handle(MethodCall("decodeHeic", mapOf("path" to "x")), decoded)
        assertEquals(listOf<Any?>(null), decoded.successes)

        val unknown = RecordingResult()
        channel.handle(MethodCall("unknown", null), unknown)
        assertEquals(1, unknown.notImplementedCount.get())
    }

    @Test
    fun disposeIsIdempotent() {
        val channel = HeicImageChannel()
        channel.dispose()
        channel.dispose()
    }

    @Test
    fun disposeCancelsQueuedTask() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return
        }
        val started = CountDownLatch(1)
        val release = CountDownLatch(1)
        val executor = Executors.newSingleThreadExecutor()
        val calls = AtomicInteger(0)
        val channel = HeicImageChannel(
            executor = executor,
            decoder = { _, _ ->
                calls.incrementAndGet()
                started.countDown()
                release.await()
                byteArrayOf(1)
            },
        )
        val first = RecordingResult()
        val second = RecordingResult()
        channel.handle(MethodCall("decodeHeic", mapOf("path" to "a")), first)
        assertTrue(started.await(5, TimeUnit.SECONDS))
        channel.handle(MethodCall("decodeHeic", mapOf("path" to "b")), second)
        Thread.sleep(50)
        channel.dispose()
        assertEquals(listOf<Any?>(null), first.successes)
        assertEquals(listOf<Any?>(null), second.successes)
        release.countDown()
        assertTrue(executor.awaitTermination(5, TimeUnit.SECONDS))

        val barrier = CountDownLatch(1)
        Handler(Looper.getMainLooper()).post { barrier.countDown() }
        assertTrue(barrier.await(5, TimeUnit.SECONDS))
        assertEquals(1, calls.get())
        assertEquals(listOf<Any?>(null), first.successes)
        assertEquals(listOf<Any?>(null), second.successes)
    }
}
