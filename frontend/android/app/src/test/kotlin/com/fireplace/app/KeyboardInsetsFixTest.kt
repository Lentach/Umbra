package com.fireplace.app

import android.app.Application
import android.graphics.Insets
import android.os.Looper
import android.view.View
import android.view.ViewTreeObserver
import android.view.WindowInsets
import android.view.WindowInsetsAnimation
import android.view.animation.LinearInterpolator
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.FlutterJNI
import io.flutter.embedding.engine.loader.FlutterLoader
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito.mock
import org.mockito.Mockito.mockingDetails
import org.mockito.Mockito.`when`
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

/**
 * The real MainActivity with the real FlutterView of the Flutter we build
 * with. Its native side is a mock, and what that is told is the keyboard's
 * height the app draws with.
 */
private fun openMainActivity(native: FlutterJNI): ActivityController<MainActivity> {
    `when`(native.isAttached).thenReturn(true)
    val app = RuntimeEnvironment.getApplication()
    // An engine from the cache registers none of the app's plugins.
    FlutterEngineCache.getInstance()
        .put("test", FlutterEngine(app, mock(FlutterLoader::class.java), native, null, false))
    return Robolectric.buildActivity(
        MainActivity::class.java,
        FlutterActivity.withCachedEngine("test").build(app),
    ).setup()
}

private fun close(activity: ActivityController<MainActivity>) {
    activity.close()
    FlutterEngineCache.getInstance().clear()
    FlutterInjector.reset()
}

/** The tests do what Android does to the window, in Android's order. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [30, 35], application = Application::class)
class KeyboardInsetsFixTest {
    private val native = mock(FlutterJNI::class.java)
    private lateinit var activity: ActivityController<MainActivity>
    private lateinit var window: View

    @Before
    fun openTheApp() {
        activity = openMainActivity(native)
        window = activity.get().window.decorView
        android(height = 0)
    }

    @After
    fun closeTheApp() = close(activity)

    @Test
    fun `the height follows the keyboard up and down, step by step`() {
        val before = heights().size
        open()
        val down = announce()
        android(height = 0)
        nextPreDraw()
        progress(down, from = 800, to = 0, fraction = 0.625f)
        window.dispatchWindowInsetsAnimationEnd(down)

        assertEquals(listOf(200, 500, 800, 300, 0), heights().drop(before))
    }

    @Test
    fun `a keyboard that was gone before its movement stays gone`() {
        open()
        android(height = 0)
        val gone = heights().size
        val down = announce()
        nextPreDraw()
        window.dispatchWindowInsetsAnimationEnd(down)

        assertStaysGone(gone)
    }

    // From Android 12 on; Android 11 sends no end here, see below.
    @Test
    @Config(sdk = [35])
    fun `a movement broken off before its start ends with the height of now`() {
        open()
        android(height = 0)
        val gone = heights().size
        val up = announce(dropped = true)
        window.dispatchWindowInsetsAnimationEnd(up)

        assertStaysGone(gone)
    }

    @Test
    fun `the last height during a movement counts, not the first`() {
        val up = announce()
        android(height = 800)
        nextPreDraw()
        android(height = 0)
        window.dispatchWindowInsetsAnimationEnd(up)

        assertEquals(0, heights().last())
    }

    @Test
    @Config(sdk = [30])
    fun `Android 11 drops a movement before its start and says nothing`() {
        open()
        announce(dropped = true)
        // The bars may move at the same time: that is no word about the keyboard.
        announce(WindowInsets.Type.systemBars())
        android(height = 0)
        nextPreDraw()

        assertEquals(0, heights().last())

        // And Flutter holds nothing back any more.
        open()
        assertEquals(800, heights().last())
        android(height = 750)
        assertEquals(750, heights().last())
    }

    @Test
    fun `a movement that starts late is not taken for a dropped one`() {
        val up = announce()
        android(height = 800)
        // The app was away: nothing is drawn, whatever else happens.
        shadowOf(Looper.getMainLooper()).idle()
        val before = heights().size
        nextPreDraw()
        progress(up, from = 0, to = 800, fraction = 0.25f)

        assertEquals(listOf(200), heights().drop(before))
    }

    /** What Flutter was told, oldest first. */
    private fun heights(): List<Int> = mockingDetails(native).invocations
        .filter { it.method.name == "setViewportMetrics" }
        .map { it.arguments[PHYSICAL_VIEW_INSET_BOTTOM] as Int }

    /** Not even once another height: the chat takes any for a keyboard that comes. */
    private fun assertStaysGone(since: Int) {
        assertEquals(emptyList<Int>(), heights().drop(since).filter { it != 0 })
        assertEquals(0, heights().last())
    }

    private fun insets(height: Int): WindowInsets = WindowInsets.Builder()
        .setInsets(WindowInsets.Type.ime(), Insets.of(0, 0, 0, height))
        .build()

    /** Android's own dispatch, from the top of the window down. */
    private fun android(height: Int) {
        window.dispatchApplyWindowInsets(insets(height))
    }

    private fun open() {
        val up = announce()
        android(height = 800)
        nextPreDraw()
        progress(up, from = 0, to = 800, fraction = 0.25f)
        progress(up, from = 0, to = 800, fraction = 0.625f)
        window.dispatchWindowInsetsAnimationEnd(up)
    }

    /**
     * As `InsetsController.startAnimation`: first the announcement, then a
     * pre-draw listener of Android's own that starts the movement, or does
     * nothing when it was cancelled by then.
     */
    private fun announce(
        type: Int = WindowInsets.Type.ime(),
        dropped: Boolean = false,
    ): WindowInsetsAnimation {
        val movement = WindowInsetsAnimation(type, LinearInterpolator(), 285)
        window.dispatchWindowInsetsAnimationPrepare(movement)
        window.viewTreeObserver.addOnPreDrawListener(
            object : ViewTreeObserver.OnPreDrawListener {
                override fun onPreDraw(): Boolean {
                    window.viewTreeObserver.removeOnPreDrawListener(this)
                    if (!dropped) {
                        window.dispatchWindowInsetsAnimationStart(
                            movement,
                            WindowInsetsAnimation.Bounds(Insets.NONE, Insets.of(0, 0, 0, 800)),
                        )
                    }
                    return true
                }
            },
        )
        return movement
    }

    private fun nextPreDraw() {
        window.viewTreeObserver.dispatchOnPreDraw()
        shadowOf(Looper.getMainLooper()).idle()
    }

    /** Both ways a Flutter version may read a step: the height, and the fraction (from 3.52 on). */
    private fun progress(movement: WindowInsetsAnimation, from: Int, to: Int, fraction: Float) {
        movement.fraction = fraction
        val height = (from + (to - from) * fraction).toInt()
        window.dispatchWindowInsetsAnimationProgress(insets(height), listOf(movement))
    }

    private companion object {
        /** Its place among the arguments of `FlutterJNI.setViewportMetrics`. */
        const val PHYSICAL_VIEW_INSET_BOTTOM = 9
    }
}

/**
 * Before Android 11 the classes the cure is made of do not exist: the app has
 * to open without touching them. A class of its own, because the one above
 * names them itself.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [29], application = Application::class)
class KeyboardInsetsFixOldAndroidTest {
    @Test
    fun `the app opens on Android 10`() {
        val activity = openMainActivity(mock(FlutterJNI::class.java))
        assertNotNull(activity.get().findViewById(FlutterActivity.FLUTTER_VIEW_ID))
        close(activity)
    }
}
