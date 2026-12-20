import AppKit

MainActor.assumeIsolated {
let application = NSApplication.shared
application.setActivationPolicy(.regular)
do {
    let support = try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,
                                               appropriateFor:nil,create:true)
    var directory = support.appendingPathComponent("Jotfinch",isDirectory:true)
    let widget = CommandLine.arguments.contains("--benchmark-widget")
    let benchmark = widget || CommandLine.arguments.contains("--benchmark-desktop")
    if benchmark {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("jotfinch-benchmark-" + newID())
    }
    #if DEBUG
    if !benchmark, let folder = ProcessInfo.processInfo.environment["JF_DEMO_HOME"] {
        directory = URL(fileURLWithPath:folder,isDirectory:true)
    }
    #endif
    let delegate = try App(store:Store(at:directory))
    if benchmark { try delegate.prepareBenchmark(widget:widget) }
    #if DEBUG
    if !benchmark, let output = ProcessInfo.processInfo.environment["JF_PREVIEW"], ProcessInfo.processInfo.environment["JF_DEMO_HOME"] != nil {
        try delegate.preparePreview()
        DispatchQueue.main.asyncAfter(deadline:.now()+1.5) {
            delegate.capture(output)
            NSApp.terminate(nil)
        }
    }
    #endif
    application.delegate = delegate
    withExtendedLifetime(delegate) { application.run() }
} catch {
    NSAlert(error:error).runModal()
}
}
