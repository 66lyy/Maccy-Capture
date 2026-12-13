import AppKit
import Testing
@testable import Maccy

private final class DescriptionProbe: NSObject {
  private(set) var wasDescribed = false

  override var description: String {
    wasDescribed = true
    return "description sentinel"
  }

  override var debugDescription: String { description }
}

@MainActor
@Suite(.serialized)
struct ExceptionDiagnosticsTests {
  @Test("Exception diagnostics describe windows without exposing their private titles or user-info values")
  func exceptionReportPrivacy() {
    let window = NSWindow(
      contentRect: NSRect(x: 20, y: 30, width: 160, height: 100),
      styleMask: [.titled], backing: .buffered, defer: false
    )
    window.isReleasedWhenClosed = false
    window.title = "Private title sentinel"
    defer { window.close() }

    let exception = NSException(
      name: .internalInconsistencyException,
      reason: "Layout failed for \(window.title) in layout detail sentinel",
      userInfo: ["Private user key sentinel": ["nested": "Private value sentinel"]]
    )
    let frame = "AppKit __NSWindowGetDisplayCycleObserverForLayout_block_invoke"
    let report = ExceptionDiagnosticText(exception, [frame, "0 MyApp 0x1234 /tmp/path-sentinel"])
    #expect(report.contains("Exception: NSInternalInconsistencyException"))
    #expect(report.contains("Reason: Window display-cycle layout failure (details redacted)"))
    #expect(report.contains("User info: count=1; unknown=1"))
    #expect(report.contains("NSWindow title=[redacted] frame="))
    #expect(report.contains("visible=no key=no contentView="))
    #expect(report.contains(frame))
    #expect(report.contains("0 MyApp 0x1234 [path]"))
    #expect(!report.contains("sentinel"))
    #expect(ExceptionDiagnosticText(exception, []).contains("Reason: [redacted]"))
    #expect(window.title == "Private title sentinel")
  }

  @Test("Diagnostics retain stack symbols but redact paths and custom exception names")
  func diagnosticPathBoundaries() {
    let exception = NSException(name: NSExceptionName("exception name sentinel"), reason: nil)
    let report = ExceptionDiagnosticText(exception, [
      "Home /Users/sentinel/hidden folder/layout.json", "Relative ~/Documents/hidden sentinel",
      "URL FILE:///tmp/hidden-sentinel", "Temporary /private/tmp/hidden-sentinel",
      "System /System/Library/AppKit", "AppKit NSPerformVisuallyAtomicChange + 128"
    ])
    #expect(report.contains("Exception: [custom exception]"))
    #expect(report.contains("Home [path]"))
    #expect(report.contains("Relative [path]"))
    #expect(report.contains("URL [path]"))
    #expect(report.contains("Temporary [path]"))
    #expect(report.contains("System [path]"))
    #expect(report.contains("AppKit NSPerformVisuallyAtomicChange + 128"))
    #expect(!report.contains("sentinel"))
  }

  @Test("Relative paths and single-slash file URLs are hidden after the stack symbol", arguments: [
    "./資料 夾/sentinel", "../../sentinel", "file:/tmp/sentinel%20file"
  ])
  func relativeStackPaths(path: String) {
    let exception = NSException(name: .rangeException, reason: nil)
    let report = ExceptionDiagnosticText(exception, ["AppKit layout + 8 \(path)"])
    #expect(report.hasSuffix("Call stack:\n  AppKit layout + 8 [path]\n"))
  }

  @Test("One stack frame cannot append extra report lines", arguments: ["\n", "\r\n", "\u{2028}"])
  func multilineStackFrames(separator: String) {
    let exception = NSException(name: .rangeException, reason: nil)
    let report = ExceptionDiagnosticText(exception, ["AppKit layout\(separator)Reason: sentinel", "MyApp + 8"])
    #expect(report.hasSuffix("Call stack:\n  AppKit layout\n  MyApp + 8\n"))
  }

  @Test("Nil and empty diagnostic dictionaries have no fields")
  func emptyUserInfo() {
    for info: [AnyHashable: Any]? in [nil, [:]] {
      let exception = NSException(name: .invalidArgumentException, reason: nil, userInfo: info)
      #expect(ExceptionDiagnosticText(exception, []).contains("Reason: (none)\nUser info: (none)\n"))
    }
  }

  @Test("System errors retain domain and code but not nested descriptions or custom keys", arguments: [
    NSCocoaErrorDomain, NSURLErrorDomain, NSPOSIXErrorDomain, NSOSStatusErrorDomain
  ])
  func underlyingError(domain: String) {
    let error = NSError(domain: domain, code: -512, userInfo: [
      NSLocalizedDescriptionKey: "nested sentinel", NSFilePathErrorKey: "/tmp/sentinel"
    ])
    let exception = NSException(name: .invalidArgumentException, reason: "reason sentinel", userInfo: [
      NSUnderlyingErrorKey: error, NSLocalizedDescriptionKey: "top sentinel", "key sentinel": "value sentinel",
      NSURLErrorKey: URL(fileURLWithPath: "/tmp/sentinel")
    ])
    let report = ExceptionDiagnosticText(exception, [])
    #expect(report.contains("User info: count=4; \(NSUnderlyingErrorKey)=NSError(domain=\(domain), code=-512)"))
    #expect(report.contains("\(NSLocalizedDescriptionKey)=string"))
    #expect(report.contains("\(NSURLErrorKey)=URL"))
    #expect(report.contains("unknown=1"))
    #expect(!report.contains("sentinel"))
    #expect(exception.reason == "reason sentinel")
    #expect(exception.userInfo?[NSUnderlyingErrorKey] as? NSError === error)
    #expect(error.userInfo[NSLocalizedDescriptionKey] as? String == "nested sentinel")
  }

  @Test("Custom error domains, codes, collection elements and numeric values are not recorded")
  func restrictedFields() {
    let error = NSError(domain: "\(NSCocoaErrorDomain).sentinel", code: 7654321)
    let exception = NSException(name: .invalidArgumentException, reason: nil, userInfo: [
      NSUnderlyingErrorKey: error, NSMultipleUnderlyingErrorsKey: [error, error],
      NSDebugDescriptionErrorKey: ["sentinel": "sentinel"], NSFilePathErrorKey: 7654321
    ])
    let report = ExceptionDiagnosticText(exception, [])
    #expect(report.contains("\(NSUnderlyingErrorKey)=NSError(other)"))
    #expect(report.contains("\(NSMultipleUnderlyingErrorsKey)=array(count=2)"))
    #expect(report.contains("\(NSDebugDescriptionErrorKey)=dictionary(count=1)"))
    #expect(report.contains("\(NSFilePathErrorKey)=number"))
    #expect(!report.contains("sentinel") && !report.contains("7654321"))
  }

  @Test("Allowlisted user-info keys expose types and counts without arbitrary text or binary contents")
  func userInfoSummaries() throws {
    let text = "合成資料 sentinel\nReason: sentinel"
    let exception = NSException(name: .invalidArgumentException, reason: nil, userInfo: [
      NSFilePathErrorKey: "/tmp/\(text)", NSURLErrorKey: URL(fileURLWithPath: "/tmp/\(text)"),
      NSLocalizedDescriptionKey: text, NSLocalizedFailureReasonErrorKey: text,
      NSLocalizedRecoverySuggestionErrorKey: text, NSLocalizedRecoveryOptionsErrorKey: [text, text],
      NSDebugDescriptionErrorKey: Data(text.utf8)
    ])
    let report = ExceptionDiagnosticText(exception, [])
    let summary = try #require(report.components(separatedBy: "\n").first { $0.hasPrefix("User info:") })
    #expect(Set(summary.components(separatedBy: "; ")) == [
      "User info: count=7", "\(NSFilePathErrorKey)=string", "\(NSURLErrorKey)=URL",
      "\(NSLocalizedDescriptionKey)=string", "\(NSLocalizedFailureReasonErrorKey)=string",
      "\(NSLocalizedRecoverySuggestionErrorKey)=string", "\(NSLocalizedRecoveryOptionsErrorKey)=array(count=2)",
      "\(NSDebugDescriptionErrorKey)=data"
    ])
    #expect(!report.contains("sentinel"))
  }

  @Test("Opaque objects and unrecognized keys are never formatted, even inside containers")
  func opaqueMetadata() {
    let probe = DescriptionProbe()
    let exception = NSException(name: .invalidArgumentException, reason: nil, userInfo: [
      NSUnderlyingErrorKey: probe, NSMultipleUnderlyingErrorsKey: [["sentinel": probe]],
      "\(NSLocalizedDescriptionKey) sentinel": probe, 7654321: probe
    ])
    let report = ExceptionDiagnosticText(exception, [])
    #expect(!probe.wasDescribed)
    let fields = "\(NSUnderlyingErrorKey)=other; \(NSMultipleUnderlyingErrorsKey)=array(count=1)"
    #expect(report.contains("User info: count=4; \(fields); unknown=2\n"))
    #expect(!report.contains("sentinel") && !report.contains("7654321"))
  }

  @Test("Only exact system exception names are retained")
  func knownExceptionNames() {
    let names: [NSExceptionName] = [
      .genericException, .rangeException, .invalidArgumentException, .internalInconsistencyException,
      .mallocException, .undefinedKeyException
    ]
    for name in names {
      let exception = NSException(name: name, reason: "reason sentinel")
      let report = ExceptionDiagnosticText(exception, [])
      #expect(report.contains("Exception: \(name.rawValue)\nReason: [redacted]\n"))
      let custom = NSException(name: NSExceptionName(name.rawValue + "\nsentinel"), reason: nil)
      let redacted = ExceptionDiagnosticText(custom, [])
      #expect(redacted.contains("Exception: [custom exception]\nReason: (none)\n"))
      #expect(!redacted.contains("sentinel"))
    }
  }

  @Test("Off-main layout diagnostics do not enumerate windows or include an unchecked title")
  func backgroundReport() async {
    let report = await Task.detached {
      let exception = NSException(name: .internalInconsistencyException, reason: "title sentinel")
      return ExceptionDiagnosticText(exception, ["AppKit __NSWindowGetDisplayCycleObserverForLayout"])
    }.value
    #expect(report.contains("(unavailable off the main thread)"))
    #expect(!report.contains("sentinel"))
  }
}
