import SwiftUI
import VisionKit

struct Scanner: UIViewControllerRepresentable {
    let result: (String?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(result) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let camera = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                               recognizesMultipleItems: false, isHighlightingEnabled: true)
        camera.delegate = context.coordinator
        do { try camera.startScanning() }
        catch { Task { @MainActor in context.coordinator.finish(nil) } }
        return camera
    }

    func updateUIViewController(_ camera: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ camera: DataScannerViewController, coordinator: Coordinator) {
        camera.stopScanning()
    }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var callback: ((String?) -> Void)?
        init(_ callback: @escaping (String?) -> Void) { self.callback = callback }
        func finish(_ code: String?) { callback?(code); callback = nil }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for case let .barcode(item) in addedItems {
                guard let code = item.payloadStringValue else { continue }
                dataScanner.stopScanning()
                finish(code)
                break
            }
        }
        func dataScanner(_ dataScanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            finish(nil)
        }
    }
}
