//
//  ExportSupport.swift
//  signin
//

import Foundation
import SwiftUI
import UIKit
import PDFKit

enum ExportSupport {
    private static let exportInkColor = UIColor.black
    private static let exportSecondaryColor = UIColor.darkGray
    private typealias FieldMap = [String: CGRect]

    static func exportJSON(for session: ExportedSession) throws -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        let data = try encoder.encode(session)
        let filename = "Group-SignIn-\(session.setup.location.replacingOccurrences(of: " ", with: "-"))-\(SignInFormatters.filenameDate.string(from: session.setup.date)).json"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        try data.write(to: url, options: .atomic)
        return url
    }

    static func exportPDF(for session: ExportedSession) throws -> URL {
        let data = pdfData(for: session)
        let filename = "Group-SignIn-\(session.setup.location.replacingOccurrences(of: " ", with: "-"))-\(SignInFormatters.filenameDate.string(from: session.setup.date)).pdf"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        try data.write(to: url, options: .atomic)
        return url
    }

    static func pdfData(for session: ExportedSession) -> Data {
        if let data = templatePDFData(for: session) {
            return data
        }

        let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        let renderer = UIGraphicsPDFRenderer(bounds: bounds)
        let data = renderer.pdfData { context in
            let signIns = session.signIns
            let chunks = stride(from: 0, to: max(signIns.count, 1), by: 8).map {
                Array(signIns[$0..<min($0 + 8, signIns.count)])
            }

            let pages = chunks.isEmpty ? [[]] : chunks
            for (pageIndex, chunk) in pages.enumerated() {
                context.beginPage()
                drawLegacyPage(in: bounds, context: context.cgContext, session: session, signIns: chunk, pageIndex: pageIndex, totalPages: pages.count)
            }
        }

        return data
    }

    private static func templatePDFData(for session: ExportedSession) -> Data? {
        guard
            let templateURL = Bundle.main.url(forResource: "NewPDF", withExtension: "pdf"),
            let pdfDocument = PDFDocument(url: templateURL),
            let pdfPage = pdfDocument.page(at: 0),
            let document = CGPDFDocument(templateURL as CFURL),
            let templatePage = document.page(at: 1)
        else {
            return nil
        }

        let cropBox = templatePage.getBoxRect(.cropBox)
        let bounds = cropBox.isEmpty ? CGRect(x: 0, y: 0, width: 792, height: 612) : cropBox
        let fieldMap = makeFieldMap(from: pdfPage, pageBounds: bounds)
        let renderer = UIGraphicsPDFRenderer(bounds: bounds)

        return renderer.pdfData { context in
            let signIns = session.signIns
            let chunks = stride(from: 0, to: max(signIns.count, 1), by: 12).map {
                Array(signIns[$0..<min($0 + 12, signIns.count)])
            }
            let pages = chunks.isEmpty ? [[]] : chunks

            for (pageIndex, chunk) in pages.enumerated() {
                context.beginPage()
                drawTemplatePage(
                    in: bounds,
                    context: context.cgContext,
                    templatePage: templatePage,
                    fieldMap: fieldMap,
                    session: session,
                    signIns: chunk,
                    pageIndex: pageIndex,
                    totalPages: pages.count
                )
            }
        }
    }

    private static func drawTemplatePage(
        in bounds: CGRect,
        context: CGContext,
        templatePage: CGPDFPage,
        fieldMap: FieldMap,
        session: ExportedSession,
        signIns: [ParticipantSignIn],
        pageIndex: Int,
        totalPages: Int
    ) {
        context.saveGState()
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.drawPDFPage(templatePage)
        context.restoreGState()

        let endTime = session.end.map { SignInFormatters.timeOnly.string(from: $0.endTime) } ?? ""
        let counselorName = session.end?.counselorSignName ?? session.setup.counselorName

        let footerStyle = textStyle(size: 10, weight: .regular, color: exportSecondaryColor)

        drawFieldText("Location", text: session.setup.location, fieldMap: fieldMap)
        drawFieldText("Date", text: shortDate(session.setup.date), fieldMap: fieldMap, alignment: .center, verticalInset: 6)
        drawFieldText("Start time", text: shortTimeString(SignInFormatters.timeOnly.string(from: session.setup.startTime)), fieldMap: fieldMap, alignment: .center, verticalInset: 6)
        drawFieldText("End time", text: shortTimeString(endTime), fieldMap: fieldMap, alignment: .center, verticalInset: 6)
        drawFieldText("Group Topic", text: session.setup.topic, fieldMap: fieldMap)
        drawFieldText("Counselor", text: counselorName, fieldMap: fieldMap)
        drawSignatureField("Signature", signature: session.end?.counselorSignature, fieldMap: fieldMap)

        for rowIndex in 0..<12 {
            guard rowIndex < signIns.count else { continue }
            let signIn = signIns[rowIndex]
            let displayIndex = pageIndex * 12 + rowIndex + 1
            drawFieldText("Patient Name\(displayIndex)", text: signIn.name, fieldMap: fieldMap)
            drawFieldText("SAGE Number\(displayIndex)", text: signIn.sageNumber, fieldMap: fieldMap, alignment: .center)
            drawSignatureField("Signature\(displayIndex)", signature: signIn.signature, fieldMap: fieldMap)
        }

        if totalPages > 1 {
            let footer = "Page \(pageIndex + 1) of \(totalPages)"
            drawText(footer, in: CGRect(x: bounds.width - 100, y: bounds.height - 18, width: 84, height: 12), attributes: footerStyle)
        }
    }

    private static func drawLegacyPage(
        in bounds: CGRect,
        context: CGContext,
        session: ExportedSession,
        signIns: [ParticipantSignIn],
        pageIndex: Int,
        totalPages: Int
    ) {
        let setup = session.setup
        let end = session.end

        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 24, weight: .bold),
            .foregroundColor: exportInkColor
        ]
        let headingAttributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: exportSecondaryColor
        ]
        let valueAttributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 14, weight: .semibold),
            .foregroundColor: exportInkColor
        ]
        let tableHeaderAttributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 11, weight: .bold),
            .foregroundColor: exportSecondaryColor
        ]
        let bodyAttributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 11, weight: .regular),
            .foregroundColor: exportInkColor
        ]

        UIColor.systemGroupedBackground.setFill()
        context.fill(bounds)

        let cardRect = bounds.insetBy(dx: 32, dy: 32)
        let cardPath = UIBezierPath(roundedRect: cardRect, cornerRadius: 20)
        UIColor.white.setFill()
        cardPath.fill()

        UIColor.separator.setStroke()
        cardPath.lineWidth = 1
        cardPath.stroke()

        NSString(string: "Group Counseling Sign-In").draw(at: CGPoint(x: 54, y: 56), withAttributes: titleAttributes)
        NSString(string: "Generated \(SignInFormatters.timestamp.string(from: session.exportedAt))").draw(at: CGPoint(x: 54, y: 88), withAttributes: headingAttributes)

        let infoColumns: [(String, String)] = [
            ("Counselor", setup.counselorName),
            ("Location", setup.location),
            ("Date", SignInFormatters.dateOnly.string(from: setup.date)),
            ("Start", SignInFormatters.timeOnly.string(from: setup.startTime)),
            ("End", end.map { SignInFormatters.timeOnly.string(from: $0.endTime) } ?? "Not ended"),
            ("Topic", setup.topic)
        ]

        var infoY: CGFloat = 122
        for row in stride(from: 0, to: infoColumns.count, by: 2) {
            let left = infoColumns[row]
            let right = infoColumns[min(row + 1, infoColumns.count - 1)]
            drawInfoCell(title: left.0, value: left.1, frame: CGRect(x: 54, y: infoY, width: 230, height: 48), titleAttributes: headingAttributes, valueAttributes: valueAttributes)
            drawInfoCell(title: right.0, value: right.1, frame: CGRect(x: 304, y: infoY, width: 254, height: 48), titleAttributes: headingAttributes, valueAttributes: valueAttributes)
            infoY += 56
        }

        let tableTop = infoY + 18
        let tableRect = CGRect(x: 54, y: tableTop, width: 504, height: 360)
        UIColor.secondarySystemBackground.setFill()
        UIBezierPath(roundedRect: tableRect, cornerRadius: 14).fill()

        NSString(string: "PATIENT").draw(at: CGPoint(x: 68, y: tableTop + 12), withAttributes: tableHeaderAttributes)
        NSString(string: "SAGE").draw(at: CGPoint(x: 266, y: tableTop + 12), withAttributes: tableHeaderAttributes)
        NSString(string: "SIGNED").draw(at: CGPoint(x: 344, y: tableTop + 12), withAttributes: tableHeaderAttributes)
        NSString(string: "SIGNATURE").draw(at: CGPoint(x: 444, y: tableTop + 12), withAttributes: tableHeaderAttributes)

        let rowTop = tableTop + 34
        let rowHeight: CGFloat = 40
        for index in 0..<8 {
            let y = rowTop + CGFloat(index) * rowHeight
            let line = UIBezierPath()
            line.move(to: CGPoint(x: 64, y: y))
            line.addLine(to: CGPoint(x: 548, y: y))
            UIColor.separator.setStroke()
            line.lineWidth = 0.7
            line.stroke()
        }

        for (index, signIn) in signIns.enumerated() {
            let textY = rowTop + CGFloat(index) * rowHeight + 12
            NSString(string: signIn.name).draw(at: CGPoint(x: 68, y: textY), withAttributes: bodyAttributes)
            NSString(string: signIn.sageNumber.isEmpty ? "—" : signIn.sageNumber).draw(at: CGPoint(x: 266, y: textY), withAttributes: bodyAttributes)
            NSString(string: SignInFormatters.timeOnly.string(from: signIn.signedAt)).draw(at: CGPoint(x: 344, y: textY), withAttributes: bodyAttributes)

            let signatureImage = signIn.signature.image(
                size: CGSize(width: 110, height: 28),
                strokeColor: exportInkColor
            )
            signatureImage.draw(in: CGRect(x: 434, y: textY - 8, width: 100, height: 24))
        }

        let footerTop = bounds.height - 150
        if let end {
            NSString(string: "Counselor Signature").draw(at: CGPoint(x: 54, y: footerTop), withAttributes: headingAttributes)
            end.counselorSignature.image(
                size: CGSize(width: 220, height: 52),
                strokeColor: exportInkColor
            ).draw(in: CGRect(x: 54, y: footerTop + 18, width: 220, height: 52))
            NSString(string: end.counselorSignName).draw(at: CGPoint(x: 54, y: footerTop + 74), withAttributes: valueAttributes)
        }

        let pageText = "Page \(pageIndex + 1) of \(totalPages)"
        let pageSize = pageText.size(withAttributes: headingAttributes)
        NSString(string: pageText).draw(
            at: CGPoint(x: bounds.width - pageSize.width - 54, y: bounds.height - 48),
            withAttributes: headingAttributes
        )
    }

    private static func drawInfoCell(
        title: String,
        value: String,
        frame: CGRect,
        titleAttributes: [NSAttributedString.Key: Any],
        valueAttributes: [NSAttributedString.Key: Any]
    ) {
        NSString(string: title.uppercased()).draw(at: frame.origin, withAttributes: titleAttributes)
        NSString(string: value.isEmpty ? "—" : value).draw(
            in: CGRect(x: frame.minX, y: frame.minY + 16, width: frame.width, height: frame.height - 16),
            withAttributes: valueAttributes
        )
    }

    private static func drawText(
        _ text: String,
        in rect: CGRect,
        attributes: [NSAttributedString.Key: Any]
    ) {
        NSString(string: text.isEmpty ? " " : text).draw(in: rect, withAttributes: attributes)
    }

    private static func drawFieldText(
        _ fieldName: String,
        text: String,
        fieldMap: FieldMap,
        alignment: NSTextAlignment = .left,
        verticalInset: CGFloat = 4
    ) {
        guard let rect = fieldMap[fieldName] else { return }
        let insetRect = rect.insetBy(dx: 4, dy: verticalInset)
        drawText(
            text,
            in: insetRect,
            attributes: alignedTextStyle(size: fontSize(for: rect), weight: .semibold, color: exportInkColor, alignment: alignment)
        )
    }

    private static func drawSignatureField(
        _ fieldName: String,
        signature: SignatureData?,
        fieldMap: FieldMap
    ) {
        guard
            let signature,
            !signature.isEmpty,
            let rect = fieldMap[fieldName]
        else { return }

        let insetRect = rect.insetBy(dx: 6, dy: 4)
        signature.image(size: insetRect.size, lineWidth: 1.9, strokeColor: exportInkColor).draw(in: insetRect)
    }

    private static func textStyle(
        size: CGFloat,
        weight: UIFont.Weight,
        color: UIColor = .label
    ) -> [NSAttributedString.Key: Any] {
        [
            .font: UIFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color
        ]
    }

    private static func centeredTextStyle(
        size: CGFloat,
        weight: UIFont.Weight,
        color: UIColor = .label
    ) -> [NSAttributedString.Key: Any] {
        alignedTextStyle(size: size, weight: weight, color: color, alignment: .center)
    }

    private static func alignedTextStyle(
        size: CGFloat,
        weight: UIFont.Weight,
        color: UIColor = .label,
        alignment: NSTextAlignment
    ) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byClipping

        return [
            .font: UIFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ]
    }

    private static func fontSize(for rect: CGRect) -> CGFloat {
        min(max(rect.height * 0.45, 11), 15)
    }

    private static func makeFieldMap(from page: PDFPage, pageBounds: CGRect) -> FieldMap {
        Dictionary(uniqueKeysWithValues: page.annotations.compactMap { annotation in
            guard let fieldName = annotation.fieldName, !fieldName.isEmpty else { return nil }
            let bounds = annotation.bounds
            let converted = CGRect(
                x: bounds.minX,
                y: pageBounds.height - bounds.maxY,
                width: bounds.width,
                height: bounds.height
            )
            return (fieldName, converted)
        })
    }

    private static func shortDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM/dd/yyyy"
        return formatter.string(from: date)
    }

    private static func shortTime(_ date: Date) -> String {
        shortTimeString(SignInFormatters.timeOnly.string(from: date))
    }

    private static func shortTimeString(_ value: String) -> String {
        value
            .replacingOccurrences(of: " ", with: "")
            .lowercased()
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
