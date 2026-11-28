import AppKit
import Vision
import CoreGraphics

struct QRHit: Sendable {
    let text: String
    let url: URL
    let page: Int?
    let position: CGRect
}

enum QRScan {
    static func read(_ urls: [URL], pages: [Int]? = nil, inputs: PDFWork.Inputs = .init()) throws -> [QRHit] {
        var hits = [QRHit](), scanned = 0
        func scan(_ image: CGImage, source: URL, page: Int?) throws {
            try Task.checkCancellation()
            let request = VNDetectBarcodesRequest(); request.symbologies = [.qr]
            try VNImageRequestHandler(cgImage:image,options:[:]).perform([request])
            for result in request.results ?? [] {
                guard let text = result.payloadStringValue else { throw FileProblem("A QR code contains non-text data.") }
                hits.append(QRHit(text:text,url:source,page:page,position:result.boundingBox))
                guard hits.count <= 4096 else { throw FileProblem("Scan exceeds 4,096 results.") }
            }
            scanned += 1
            guard scanned <= 500 else { throw FileProblem("Choose up to 500 images or pages per scan.") }
        }
        for source in urls {
            if source.pathExtension.lowercased() == "pdf" {
                var captured = inputs
                let input = try captured.capture(source)
                defer { withExtendedLifetime(input) {} }
                let doc = try input.checkedDocument()
                let numbers = pages ?? Array(1...doc.numberOfPages)
                guard numbers.count <= 500-scanned else { throw FileProblem("Choose up to 500 pages per scan.") }
                for n in numbers {
                    try autoreleasepool {
                        guard n >= 1, n <= doc.numberOfPages, let page = doc.page(at:n) else { throw FileProblem("Invalid page selection.") }
                        try scan(PDFWork.pageBitmap(page,dpi:150),source:source,page:n)
                    }
                }
            } else { try autoreleasepool { try scan(MacExports.image(source),source:source,page:nil) } }
        }
        return hits
    }
}

