import UIKit
import Capacitor

// The app's root view controller (Main.storyboard). Same as Capacitor's own,
// plus registering the app's local native plugins.
class MainViewController: CAPBridgeViewController {
    override open func capacitorDidLoad() {
        bridge?.registerPluginInstance(LivePracticePlugin())
    }
}
