import CoreGraphics
import Foundation

protocol FrameCaptureService: AnyObject, Sendable {
    var onFrame: ((CapturedFrame) -> Void)? { get set }
    var onError: ((Error) -> Void)? { get set }

    /// The window being captured; nil for a whole display.
    var capturedWindowID: CGWindowID? { get }

    func start() async throws
    func stop() async
    func reconfigure(target: CaptureTarget) async throws
    func reconfigure(configuration: CaptureConfiguration) async throws
}
