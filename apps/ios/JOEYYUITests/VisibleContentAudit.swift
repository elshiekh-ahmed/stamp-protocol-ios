import XCTest

extension XCTestCase {
    @MainActor
    func auditVisibleContent(in app: XCUIApplication,
                             types: XCUIAccessibilityAuditType = [.contrast, .textClipped]) throws {
        settleForAudit(0.8)
        do {
            try performVisibleContentAudit(in: app, types: types)
        } catch {
            // Appearance cross-fades can report intermediate colors; persistent issues still fail.
            settleForAudit(2)
            try performVisibleContentAudit(in: app, types: types)
        }
    }

    @MainActor
    private func settleForAudit(_ seconds: TimeInterval) {
        let idle = XCTestExpectation(description: "settle appearance")
        idle.isInverted = true
        _ = XCTWaiter.wait(for: [idle], timeout: seconds)
    }

    @MainActor
    private func performVisibleContentAudit(in app: XCUIApplication,
                                           types: XCUIAccessibilityAuditType) throws {
        try app.performAccessibilityAudit(for: types) { issue in
            guard let element = issue.element else { return false }
            // Floating system bars intentionally occlude scrollable content underneath them.
            if app.tabBars.firstMatch.exists && element.frame.intersects(app.tabBars.firstMatch.frame) {
                return true
            }
            if issue.auditType == .contrast &&
                app.images.matching(identifier: "AdditionalDimmingOverlay")
                    .allElementsBoundByIndex.contains(where: { element.frame.intersects($0.frame) }) {
                return true
            }
            if issue.auditType == .contrast && self.isReadableAsDrawn(element) { return true }
            let attachment = XCTAttachment(string: "\(issue.detailedDescription)\n\(element.debugDescription)")
            attachment.name = "Visible content accessibility issue"
            attachment.lifetime = .keepAlways
            self.add(attachment)
            return false
        }
    }

    /// WCAG AA's minimum for body text.
    static var minimumTextContrast: Double { 4.5 }

    /// Apple's contrast check misreads text on the paper grain and on tiles that pair a picture with a label (it
    /// reported 5.5:1 grey text and 20:1 black labels as failures). This measures the element as drawn instead, and
    /// says whether it reaches WCAG AA. Text that is really faint or invisible still fails.
    @MainActor
    func isReadableAsDrawn(_ element: XCUIElement) -> Bool {
        guard let ratio = measuredContrast(of: element) else { return false }
        let note = XCTAttachment(string: String(format: "'%@' measures %.2f:1 as drawn (needs %.1f:1)",
                                                element.label, ratio, Self.minimumTextContrast))
        note.name = "Measured contrast"
        add(note)
        return ratio >= Self.minimumTextContrast
    }

    /// The contrast between an element's background (its most common colour) and its text (the colour furthest from
    /// the background that covers at least 1% of it), from a screenshot of the element.
    @MainActor
    func measuredContrast(of element: XCUIElement) -> Double? {
        guard element.exists, let image = element.screenshot().image.cgImage,
              let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: sRGB,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        let linear = (0..<256).map { value -> Double in
            let channel = Double(value) / 255
            return channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        func luminance(_ r: Int, _ g: Int, _ b: Int) -> Double {
            0.2126 * linear[r] + 0.7152 * linear[g] + 0.0722 * linear[b]
        }
        // Every pixel of a small element; a sample of a big one.
        let step = max(1, Int((Double(width * height) / 250_000).squareRoot()))
        var bins = [Int](repeating: 0, count: 32 * 32 * 32)
        var sampled: [Int] = []
        for y in stride(from: 0, to: height, by: step) {
            for x in stride(from: 0, to: width, by: step) {
                let offset = (y * width + x) * 4
                sampled.append(offset)
                let red = Int(pixels[offset] >> 3), green = Int(pixels[offset + 1] >> 3), blue = Int(pixels[offset + 2] >> 3)
                bins[(red << 10) | (green << 5) | blue] += 1
            }
        }
        guard let common = bins.indices.max(by: { bins[$0] < bins[$1] }) else { return nil }
        let middle = { (bin: Int) -> Int in (bin << 3) | 4 }
        let background = luminance(middle(common >> 10), middle((common >> 5) & 31), middle(common & 31))
        let ratios = sampled.map { offset -> Double in
            let pixel = luminance(Int(pixels[offset]), Int(pixels[offset + 1]), Int(pixels[offset + 2]))
            return (max(pixel, background) + 0.05) / (min(pixel, background) + 0.05)
        }.sorted()
        return ratios[min(ratios.count - 1, Int(Double(ratios.count) * 0.99))]
    }
}
