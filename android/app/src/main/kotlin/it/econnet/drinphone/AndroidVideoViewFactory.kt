package it.econnet.drinphone

import android.content.Context
import android.view.TextureView
import android.view.View
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import org.linphone.mediastream.video.capture.CaptureTextureView

/**
 * Factory Flutter [PlatformView] per il rendering video nativo di `linphone-sdk-android`
 * (`TextureView` per video remoto e `CaptureTextureView` per anteprima webcam).
 */
class AndroidVideoViewFactory(
    private val preview: Boolean,
    private val bridgeProvider: () -> LinphoneSipBridge?,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {

    override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
        if (preview) {
            val view = CaptureTextureView(context)
            bridgeProvider()?.setPreviewVideoView(view)
            AndroidVideoPlatformView(view) {
                bridgeProvider()?.clearPreviewVideoView(view)
            }
        } else {
            val view = TextureView(context)
            bridgeProvider()?.setRemoteVideoView(view)
            AndroidVideoPlatformView(view) {
                bridgeProvider()?.clearRemoteVideoView(view)
            }
        }
}

private class AndroidVideoPlatformView(
    private val nativeView: View,
    private val onDispose: () -> Unit,
) : PlatformView {
    override fun getView(): View = nativeView

    override fun dispose() {
        onDispose()
    }
}
