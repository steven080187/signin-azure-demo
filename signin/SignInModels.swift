//
//  SignInModels.swift
//  signin
//

import Foundation
import SwiftUI
import UIKit

nonisolated struct SignaturePoint: Codable, Hashable, Sendable {
    var x: CGFloat
    var y: CGFloat

    var cgPoint: CGPoint {
        CGPoint(x: x, y: y)
    }
}

nonisolated struct SignatureStroke: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var points: [SignaturePoint] = []
}

nonisolated struct SignatureData: Codable, Hashable, Sendable {
    var strokes: [SignatureStroke] = []

    var isEmpty: Bool {
        strokes.allSatisfy { $0.points.isEmpty }
    }

    mutating func startStroke(at point: CGPoint) {
        strokes.append(SignatureStroke(points: [SignaturePoint(x: point.x, y: point.y)]))
    }

    mutating func appendPoint(_ point: CGPoint) {
        guard !strokes.isEmpty else {
            startStroke(at: point)
            return
        }

        strokes[strokes.count - 1].points.append(SignaturePoint(x: point.x, y: point.y))
    }

    mutating func clear() {
        strokes.removeAll()
    }

    func image(size: CGSize, lineWidth: CGFloat = 2.5) -> UIImage {
        image(size: size, lineWidth: lineWidth, strokeColor: .black)
    }

    func image(
        size: CGSize,
        lineWidth: CGFloat = 2.5,
        strokeColor: UIColor
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = 1

        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.clear.setFill()
            context.fill(CGRect(origin: .zero, size: size))

            for stroke in strokes where !stroke.points.isEmpty {
                let path = stroke.smoothedPath(in: size)
                path.lineWidth = lineWidth
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                strokeColor.setStroke()
                path.stroke()
            }
        }
    }
}

private extension SignatureStroke {
    func smoothedPath(in size: CGSize) -> UIBezierPath {
        let path = UIBezierPath()
        let scaledPoints = points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }

        guard let first = scaledPoints.first else { return path }
        path.move(to: first)

        if scaledPoints.count == 1 {
            path.addArc(withCenter: first, radius: 0.5, startAngle: 0, endAngle: .pi * 2, clockwise: true)
            return path
        }

        if scaledPoints.count == 2 {
            path.addLine(to: scaledPoints[1])
            return path
        }

        for index in 1..<scaledPoints.count {
            let previous = scaledPoints[index - 1]
            let current = scaledPoints[index]
            let midpoint = CGPoint(x: (previous.x + current.x) / 2, y: (previous.y + current.y) / 2)

            path.addQuadCurve(to: midpoint, controlPoint: previous)

            if index == scaledPoints.count - 1 {
                path.addQuadCurve(to: current, controlPoint: current)
            }
        }

        return path
    }
}

nonisolated struct SessionSetup: Codable, Hashable, Sendable {
    var counselorName: String
    var location: String
    var date: Date
    var startTime: Date
    var topic: String
    var createdAt: Date
}

nonisolated struct ParticipantSignIn: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var sageNumber: String
    var signature: SignatureData
    var signedAt: Date
}

nonisolated struct SessionEnd: Codable, Hashable, Sendable {
    var endTime: Date
    var counselorSignName: String
    var counselorSignature: SignatureData
    var endedAt: Date
}

nonisolated struct ExportedSession: Codable, Hashable, Sendable {
    var setup: SessionSetup
    var signIns: [ParticipantSignIn]
    var end: SessionEnd?
    var patientLibrary: [String: String]
    var exportedAt: Date
}

enum SignInError: LocalizedError {
    case missingSetup
    case invalidSetup
    case invalidSignIn
    case noSignIns
    case invalidEndSession
    case unmatchedPatients([String])

    var errorDescription: String? {
        switch self {
        case .missingSetup:
            return "Start a session before exporting or signing in."
        case .invalidSetup:
            return "Enter counselor name, date, start time, and topic to begin."
        case .invalidSignIn:
            return "Each patient needs a typed name and a signature."
        case .noSignIns:
            return "No sign-ins have been captured yet."
        case .invalidEndSession:
            return "Enter the end time, counselor name, and signature before exporting the PDF."
        case let .unmatchedPatients(names):
            let preview = names.prefix(3).joined(separator: ", ")
            if names.count > 3 {
                return "Match every signer to a Patient Finder patient before saving. Still unmatched: \(preview), and \(names.count - 3) more."
            }
            return "Match every signer to a Patient Finder patient before saving. Still unmatched: \(preview)."
        }
    }
}

enum SignInFormatters {
    static let dateOnly: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        return formatter
    }()

    static let timeOnly: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    static let filenameDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static let timestamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}
