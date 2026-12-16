package com.edde746.plezy.shared

import android.app.Activity
import android.graphics.Color
import android.graphics.PixelFormat
import android.view.Gravity
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import com.edde746.plezy.mpv.OsdPlanePolicy

/** Shared Android view scaffold beneath the ExoPlayer and mpv cores. */
internal object PlayerSurfaceHost {
  /**
   * The black background is only ever visible where no below-window
   * SurfaceView punches the window: the GL-vo mpv paths, which hide the OSD
   * plane. With a full-size OSD/ASS plane in the container the whole player
   * is punched out of the window and the letterbox is that plane's pixels
   * instead; see [createOsdSurface].
   */
  fun createContainer(activity: Activity, clipChildren: Boolean = false): FrameLayout = FrameLayout(activity).apply {
    layoutParams = ViewGroup.LayoutParams(
      ViewGroup.LayoutParams.MATCH_PARENT,
      ViewGroup.LayoutParams.MATCH_PARENT
    )
    setBackgroundColor(Color.BLACK)
    this.clipChildren = clipChildren
  }

  fun createVideoSurface(activity: Activity, callback: SurfaceHolder.Callback): SurfaceView = SurfaceView(activity).apply {
    layoutParams = FrameLayout.LayoutParams(
      FrameLayout.LayoutParams.MATCH_PARENT,
      FrameLayout.LayoutParams.MATCH_PARENT
    )
    holder.addCallback(callback)
    setZOrderOnTop(false)
    setZOrderMediaOverlay(false)
    FlutterOverlayHelper.applyCompositionOrder(this, -2)
  }

  /**
   * Transparent plane directly above the video surface for the mpv
   * `vo=mediacodec` subtitle/OSD output. Media-overlay z-order keeps it above
   * the video SurfaceView but still beneath the Flutter window content.
   *
   * Being a full-size below-window SurfaceView, it punches the whole
   * container out of the window canvas, so the letterbox around the picture
   * is whatever this plane shows there. Which black survives HDR/Dolby Vision
   * output depends on the device, and any extra layer to paint the bars
   * demotes the video plane to GPU composition and drops the HDR output
   * (#2287), so the plane itself carries them:
   * - By default the fork fills the margins opaque black (mpv-build patch
   *   0106). A transparent margin scans out as the compositor's own
   *   background, which MediaTek TV pipelines render above black (gray
   *   bars, #2163). Subtitles placed in the margins draw over the fill in
   *   the same buffer.
   * - Where [DeviceQuirks.raisesGraphicsBlackInDolbyVision] holds (Amlogic
   *   Google TV boxes), that fill comes out gray and a transparent margin
   *   stays black (#2926), so mpv runs with
   *   `vo-mediacodec-letterbox-fill=no`, which leaves the margins as
   *   ExoPlayer's overlay leaves them.
   *
   * [renderScale] < 1 gives the plane a fixed buffer size below its view size
   * (see [OsdPlanePolicy]); mpv then rasterizes at that size and the
   * compositor scales the plane to the view. Re-applied on every layout so a
   * container resize keeps the ratio.
   */
  fun createOsdSurface(activity: Activity, callback: SurfaceHolder.Callback, renderScale: Float = 1f): SurfaceView = SurfaceView(activity).apply {
    layoutParams = FrameLayout.LayoutParams(
      FrameLayout.LayoutParams.MATCH_PARENT,
      FrameLayout.LayoutParams.MATCH_PARENT
    )
    holder.addCallback(callback)
    holder.setFormat(PixelFormat.TRANSLUCENT)
    setZOrderOnTop(false)
    setZOrderMediaOverlay(true)
    FlutterOverlayHelper.applyCompositionOrder(this, -1)
    if (renderScale < 1f) {
      addOnLayoutChangeListener { view, left, top, right, bottom, oldLeft, oldTop, oldRight, oldBottom ->
        if (right - left == oldRight - oldLeft && bottom - top == oldBottom - oldTop) return@addOnLayoutChangeListener
        val size = OsdPlanePolicy.fixedSizeFor(right - left, bottom - top, renderScale) ?: return@addOnLayoutChangeListener
        (view as SurfaceView).holder.setFixedSize(size.width, size.height)
      }
    }
  }

  /**
   * Moves the whole player container (video, OSD and subtitle planes) to a
   * physical-pixel rectangle of the content view, or back to full size for a
   * null [rect]. The cores re-derive their video geometry from the container
   * on the next layout, the same way a PiP window resize does.
   */
  fun setContainerRect(container: FrameLayout, rect: android.graphics.Rect?, onLayout: (Boolean) -> Unit) {
    if (!container.isAttachedToWindow) return onLayout(false)
    val lp = container.layoutParams as? FrameLayout.LayoutParams ?: FrameLayout.LayoutParams(
      FrameLayout.LayoutParams.MATCH_PARENT,
      FrameLayout.LayoutParams.MATCH_PARENT
    )
    val width = rect?.width() ?: FrameLayout.LayoutParams.MATCH_PARENT
    val height = rect?.height() ?: FrameLayout.LayoutParams.MATCH_PARENT
    val left = rect?.left ?: 0
    val top = rect?.top ?: 0
    // Flutter sends physical left coordinates even in RTL layouts.
    val gravity = Gravity.TOP or Gravity.LEFT
    if (lp.width != width || lp.height != height || lp.leftMargin != left || lp.topMargin != top || lp.gravity != gravity) {
      lp.width = width
      lp.height = height
      lp.leftMargin = left
      lp.topMargin = top
      lp.gravity = gravity
      container.layoutParams = lp
    }

    // An accepted layout request can still leave the old fullscreen surface
    // behind Flutter for a frame. Only uncover a mini window at its actual bounds.
    if (rect == null) return onLayout(true)
    fun matches() = container.left == left && container.top == top && container.width == width && container.height == height
    if (container.isLaidOut && !container.isLayoutRequested) return onLayout(matches())
    val listener = object : View.OnLayoutChangeListener, View.OnAttachStateChangeListener {
      private fun finish(placed: Boolean) {
        container.removeOnLayoutChangeListener(this)
        container.removeOnAttachStateChangeListener(this)
        onLayout(placed)
      }

      override fun onLayoutChange(v: View, l: Int, t: Int, r: Int, b: Int, oldL: Int, oldT: Int, oldR: Int, oldB: Int) = finish(matches())
      override fun onViewDetachedFromWindow(v: View) = finish(false)
      override fun onViewAttachedToWindow(v: View) = Unit
    }
    container.addOnLayoutChangeListener(listener)
    container.addOnAttachStateChangeListener(listener)
  }

  fun attachToContent(activity: Activity, container: FrameLayout): ViewGroup {
    val contentView = activity.findViewById<ViewGroup>(android.R.id.content)
    contentView.addView(container, 0)
    ensureFlutterOverlayOnTop(contentView, container)
    return contentView
  }

  fun ensureFlutterOverlayOnTop(contentView: ViewGroup, surfaceContainer: ViewGroup?): Boolean {
    val flutterContainer = FlutterOverlayHelper.findFlutterContainer(contentView, surfaceContainer)
      ?: return false
    if (contentView.getChildAt(contentView.childCount - 1) !== flutterContainer) {
      FlutterOverlayHelper.configureFlutterZOrder(contentView, flutterContainer, compositionOrder = 1)
    }
    return true
  }
}
