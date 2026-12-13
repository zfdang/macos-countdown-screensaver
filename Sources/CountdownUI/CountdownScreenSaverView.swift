import AppKit
import Darwin
import ScreenSaver

#if SWIFT_PACKAGE
  import CountdownCore
#endif

@objc(CountdownScreenSaverView)
@MainActor public final class CountdownScreenSaverView: ScreenSaverView {
  public static let preferencesDomain = "com.zfdang.CountdownScreenSaver"
  public static let configurationChanged = Notification.Name(
    "com.zfdang.CountdownScreenSaver.configurationChanged")
  /// Posted by the system when the screensaver is being dismissed. On macOS
  /// Sonoma and later the compatibility host stops calling `stopAnimation()`
  /// (Apple FB13041503), leaving the view animating on an invisible window and
  /// accumulating GPU backing stores across activations. Observing this notice
  /// and terminating the host is the workaround used by XScreenSaver/Aerial.
  public static let screenSaverWillStop = Notification.Name("com.apple.screensaver.willstop")
  /// Whether the current process is a macOS ScreenSaver host. Only real hosts
  /// may register for `com.apple.screensaver.willstop`: that notification is
  /// machine-wide, so registering from xctest, AcceptanceHost or the standalone
  /// preview app would let an unrelated screensaver dismissal terminate that
  /// process through the default `terminateHost`. Overridable in unit tests.
  static var isScreenSaverHost: () -> Bool = {
    let identifier = Bundle.main.bundleIdentifier ?? ""
    if identifier.hasPrefix("com.apple.ScreenSaver.Engine") { return true }
    let name = ProcessInfo.processInfo.processName.lowercased()
    return name.contains("screensaverengine") || name.contains("legacyscreensaver")
  }
  public let content = CountdownContentView()
  /// Terminates the screensaver host so its GPU resources are reclaimed.
  /// Overridable in tests so the process under test is not killed.
  var terminateHost: () -> Void = { exit(0) }
  private var store: ConfigurationStore!
  private var controller: ConfigurationWindowController?
  private var lastPoll: TimeInterval = -.infinity
  static let configurationPollInterval: TimeInterval = 60
  public override init?(frame: NSRect, isPreview: Bool) {
    super.init(frame: frame, isPreview: isPreview)
    configure(isPreview: isPreview)
  }
  public convenience init?(frame: NSRect, isPreview: Bool, store: ConfigurationStore) {
    self.init(frame: frame, isPreview: isPreview)
    self.store = store
    content.reset()
    reloadConfiguration()
  }
  public required init?(coder: NSCoder) {
    super.init(coder: coder)
    configure(isPreview: false)
  }
  private func configure(isPreview: Bool) {
    if let defaults = ScreenSaverDefaults(forModuleWithName: Self.preferencesDomain) {
      store = ConfigurationStore(backend: ScreenSaverDefaultsBackend(defaults: defaults))
    } else {
      store = ConfigurationStore(
        backend: DefaultsBackend(
          defaults: UserDefaults(suiteName: Self.preferencesDomain) ?? .standard))
    }
    animationTimeInterval = 1
    content.previewMode = isPreview
    content.frame = bounds
    content.autoresizingMask = [.width, .height]
    addSubview(content)
    reloadConfiguration()
    DistributedNotificationCenter.default().addObserver(
      self, selector: #selector(settingsChanged), name: Self.configurationChanged, object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(resumed), name: NSWorkspace.didWakeNotification, object: nil)
    // The full-screen host never calls stopAnimation() on Sonoma+, so dismissing
    // the saver leaves this view alive and rendering. Gate on the real host:
    // the notice is distributed machine-wide, so a non-host view (tests,
    // AcceptanceHost, standalone preview) must not register or it would exit(0)
    // when an unrelated screensaver is dismissed.
    if !isPreview && Self.isScreenSaverHost() {
      DistributedNotificationCenter.default().addObserver(
        self, selector: #selector(screenSaverWillStop),
        name: Self.screenSaverWillStop, object: nil)
    }
  }
  deinit {
    DistributedNotificationCenter.default().removeObserver(self)
    NSWorkspace.shared.notificationCenter.removeObserver(self)
  }
  @objc private func settingsChanged() { reloadConfiguration() }
  @objc private func screenSaverWillStop() {
    stopAnimation()
    terminateHost()
  }
  @objc private func resumed() {
    content.reset()
    reloadConfiguration()
  }
  public func reloadConfiguration(
    now: Date = Date(), uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
  ) {
    do {
      let config = try store.load()
      if config.revision != content.configuration.revision { content.reset() }
      content.configuration = config
      content.configurationError = nil
    } catch { content.configurationError = error }
    content.preferredLanguages = SystemLanguages.preferred
    content.update(now: now, uptime: uptime)
    lastPoll = uptime
  }
  public override func startAnimation() {
    super.startAnimation()
    content.reset()
    reloadConfiguration()
  }
  public override func stopAnimation() {
    super.stopAnimation()
    content.reset()
  }
  public override func animateOneFrame() {
    advanceFrame(now: Date(), uptime: ProcessInfo.processInfo.systemUptime)
  }
  func advanceFrame(now: Date, uptime: TimeInterval) {
    guard isAnimating else { return }
    if uptime - lastPoll >= Self.configurationPollInterval || uptime < lastPoll {
      reloadConfiguration(now: now, uptime: uptime)
    } else {
      content.update(now: now, uptime: uptime)
    }
  }
  public override var hasConfigureSheet: Bool { true }
  public override var configureSheet: NSWindow? {
    if let controller { return controller.window }
    let settings = ConfigurationWindowController(store: store)
    controller = settings
    settings.onFinish = { [weak self] in self?.controller = nil }
    settings.onSave = { [weak self] _ in
      self?.reloadConfiguration()
      DistributedNotificationCenter.default().postNotificationName(
        Self.configurationChanged, object: nil, userInfo: nil, deliverImmediately: true)
    }
    return settings.window
  }
}
