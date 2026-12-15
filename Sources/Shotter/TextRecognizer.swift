import AppKit
import Vision

/// On-device OCR and QR/barcode reading with the Vision framework.
enum TextRecognizer {
    /// What the last Capture Text put on the clipboard (for the status report).
    @MainActor static var lastText: String?

    struct Result {
        var text: String
        var codes: [String]
    }

    static func recognize(_ image: CGImage) async throws -> Result {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let textRequest = VNRecognizeTextRequest()
                textRequest.recognitionLevel = .accurate
                textRequest.usesLanguageCorrection = true
                textRequest.automaticallyDetectsLanguage = true
                let barcodeRequest = VNDetectBarcodesRequest()
                let handler = VNImageRequestHandler(cgImage: image, options: [:])
                do {
                    try handler.perform([textRequest, barcodeRequest])
                    let observations = textRequest.results ?? []
                    let text = joinLines(observations)
                    let codes = (barcodeRequest.results ?? []).compactMap { $0.payloadStringValue }
                    cont.resume(returning: Result(text: text, codes: codes))
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    /// Rebuild reading order: group observations into lines by vertical
    /// overlap, sort each line left to right, keep paragraph gaps.
    static func joinLines(_ obs: [VNRecognizedTextObservation]) -> String {
        struct Item { let box: CGRect; let text: String }
        let items = obs.compactMap { o -> Item? in
            guard let t = o.topCandidates(1).first?.string else { return nil }
            return Item(box: o.boundingBox, text: t)
        }.sorted { $0.box.midY > $1.box.midY }

        var lines: [[Item]] = []
        for item in items {
            if var last = lines.last, let ref = last.first,
               abs(ref.box.midY - item.box.midY) < min(ref.box.height, item.box.height) * 0.5 {
                last.append(item)
                lines[lines.count - 1] = last
            } else {
                lines.append([item])
            }
        }
        var out: [String] = []
        var prevBottom: CGFloat?
        var prevHeight: CGFloat = 0
        for line in lines {
            let sorted = line.sorted { $0.box.minX < $1.box.minX }
            let top = sorted.map { $0.box.maxY }.max() ?? 0
            let height = sorted.map { $0.box.height }.max() ?? 0
            if let pb = prevBottom, pb - top > max(prevHeight, height) * 0.9 { out.append("") }
            out.append(sorted.map(\.text).joined(separator: " "))
            prevBottom = sorted.map { $0.box.minY }.min()
            prevHeight = height
        }
        return out.joined(separator: "\n")
    }

    /// Text line rectangles in image pixels (top-left origin), for the
    /// highlighter to snap to.
    static func lineBoxes(_ image: CGImage) async -> [CGRect] {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let req = VNRecognizeTextRequest()
                req.recognitionLevel = .fast
                req.usesLanguageCorrection = false
                let handler = VNImageRequestHandler(cgImage: image, options: [:])
                try? handler.perform([req])
                let w = CGFloat(image.width), h = CGFloat(image.height)
                let boxes = (req.results ?? []).map { o in
                    CGRect(x: o.boundingBox.minX * w, y: (1 - o.boundingBox.maxY) * h,
                           width: o.boundingBox.width * w, height: o.boundingBox.height * h)
                }
                cont.resume(returning: boxes)
            }
        }
    }

    @MainActor
    static func recognizeAndCopy(_ image: CGImage) {
        Task { @MainActor in
            do {
                let r = try await recognize(image)
                var parts: [String] = []
                if !r.text.isEmpty { parts.append(r.text) }
                parts.append(contentsOf: r.codes.filter { !r.text.contains($0) })
                let all = parts.joined(separator: "\n")
                guard !all.isEmpty else { Toast.show("No text found"); return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(all, forType: .string)
                lastText = all
                let preview = all.replacingOccurrences(of: "\n", with: " ")
                let title = r.codes.isEmpty ? "Copied text" : (r.text.isEmpty ? "Copied QR code" : "Copied text and QR code")
                Toast.show(title, detail: String(preview.prefix(80)))
            } catch {
                Toast.show("Couldn't read text", detail: error.localizedDescription)
            }
        }
    }
}
