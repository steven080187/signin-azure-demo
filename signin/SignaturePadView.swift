//
//  SignaturePadView.swift
//  signin
//

import SwiftUI
import UIKit

struct SignaturePadView: View {
    @Binding var signature: SignatureData
    var onInteractionChanged: ((Bool) -> Void)? = nil

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 20)
                .fill(Color.white.opacity(0.98))

            RoundedRectangle(cornerRadius: 20)
                .strokeBorder(Color.black.opacity(0.08), style: StrokeStyle(lineWidth: 1, dash: [7]))

            SignatureCanvas(signature: $signature, onInteractionChanged: onInteractionChanged)
                .padding(10)

            if signature.isEmpty {
                VStack(spacing: 6) {
                    Text("Sign here")
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                    Text("Use your finger to sign")
                        .font(.system(size: 15, weight: .medium, design: .rounded))
                }
                .foregroundStyle(Color.black.opacity(0.35))
                .allowsHitTesting(false)
            }
        }
        .frame(minHeight: 220)
    }
}

private struct SignatureCanvas: UIViewRepresentable {
    @Binding var signature: SignatureData
    var onInteractionChanged: ((Bool) -> Void)?

    func makeUIView(context: Context) -> SignatureCaptureView {
        let view = SignatureCaptureView()
        view.onSignatureChanged = { updatedSignature in
            if signature != updatedSignature {
                signature = updatedSignature
            }
        }
        view.onInteractionChanged = onInteractionChanged
        view.signature = signature
        return view
    }

    func updateUIView(_ uiView: SignatureCaptureView, context: Context) {
        uiView.onSignatureChanged = { updatedSignature in
            if signature != updatedSignature {
                signature = updatedSignature
            }
        }
        uiView.onInteractionChanged = onInteractionChanged

        if uiView.signature != signature {
            uiView.signature = signature
        }
    }
}

private final class SignatureCaptureView: UIView {
    var onSignatureChanged: ((SignatureData) -> Void)?
    var onInteractionChanged: ((Bool) -> Void)?

    var signature: SignatureData = SignatureData() {
        didSet {
            if signature != oldValue {
                setNeedsDisplay()
            }
        }
    }

    private var isDrawing = false
    private weak var parentScrollView: UIScrollView?
    private var previousScrollEnabledState = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }

        isDrawing = true
        onInteractionChanged?(true)
        suspendAncestorScrolling()
        var updatedSignature = signature
        updatedSignature.startStroke(at: normalize(touch.location(in: self)))
        signature = updatedSignature
        onSignatureChanged?(updatedSignature)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isDrawing, let touch = touches.first else { return }

        var updatedSignature = signature
        let samples = event?.coalescedTouches(for: touch) ?? [touch]

        for sample in samples {
            updatedSignature.appendPoint(normalize(sample.location(in: self)))
        }

        signature = updatedSignature
        onSignatureChanged?(updatedSignature)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        finishTouch(touches.first, event: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        finishTouch(touches.first, event: event)
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }

        context.setLineWidth(3.0)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setStrokeColor(UIColor.black.withAlphaComponent(0.82).cgColor)

        for stroke in signature.strokes {
            let path = smoothPath(for: stroke, in: bounds.size)
            context.addPath(path.cgPath)
            context.strokePath()
        }
    }

    private func finishTouch(_ touch: UITouch?, event: UIEvent?) {
        guard isDrawing else { return }
        defer {
            isDrawing = false
            onInteractionChanged?(false)
            restoreAncestorScrolling()
        }

        guard let touch else { return }

        var updatedSignature = signature
        let samples = event?.coalescedTouches(for: touch) ?? [touch]

        for sample in samples {
            updatedSignature.appendPoint(normalize(sample.location(in: self)))
        }

        signature = updatedSignature
        onSignatureChanged?(updatedSignature)
    }

    private func normalize(_ point: CGPoint) -> CGPoint {
        guard bounds.width > 0, bounds.height > 0 else { return .zero }

        let x = min(max(point.x / bounds.width, 0), 1)
        let y = min(max(point.y / bounds.height, 0), 1)
        return CGPoint(x: x, y: y)
    }

    private func suspendAncestorScrolling() {
        guard parentScrollView == nil else {
            previousScrollEnabledState = parentScrollView?.isScrollEnabled ?? true
            parentScrollView?.isScrollEnabled = false
            return
        }

        var candidate = superview
        while let view = candidate {
            if let scrollView = view as? UIScrollView {
                parentScrollView = scrollView
                previousScrollEnabledState = scrollView.isScrollEnabled
                scrollView.isScrollEnabled = false
                return
            }
            candidate = view.superview
        }
    }

    private func restoreAncestorScrolling() {
        guard let scrollView = parentScrollView else { return }
        scrollView.isScrollEnabled = previousScrollEnabledState
    }

    private func smoothPath(for stroke: SignatureStroke, in size: CGSize) -> UIBezierPath {
        let path = UIBezierPath()
        let points = stroke.points.map {
            CGPoint(x: $0.x * size.width, y: $0.y * size.height)
        }

        guard let first = points.first else { return path }
        path.move(to: first)

        if points.count == 1 {
            path.addArc(withCenter: first, radius: 0.5, startAngle: 0, endAngle: .pi * 2, clockwise: true)
            return path
        }

        if points.count == 2 {
            path.addLine(to: points[1])
            return path
        }

        for index in 1..<points.count {
            let previous = points[index - 1]
            let current = points[index]
            let midpoint = CGPoint(x: (previous.x + current.x) / 2, y: (previous.y + current.y) / 2)

            if index == 1 {
                path.addQuadCurve(to: midpoint, controlPoint: previous)
            } else {
                path.addQuadCurve(to: midpoint, controlPoint: previous)
            }

            if index == points.count - 1 {
                path.addQuadCurve(to: current, controlPoint: current)
            }
        }

        return path
    }
}
