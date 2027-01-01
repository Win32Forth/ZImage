import AppKit
import SwiftUI

/// One click on a slider's name or its readout.
enum SliderStep {
    static let amount = 0.1

    /// `delta` is added, then the result stays inside `range`.
    static func stepped(_ value: Double, by delta: Double, in range: ClosedRange<Double>) -> Double {
        let next = value + delta
        if next < range.lowerBound { return range.lowerBound }
        if next > range.upperBound { return range.upperBound }
        return next
    }
}

/// The middle of a slider track. A double-click on the knob returns the value here.
enum SliderReset {
    static func middle(of range: ClosedRange<Double>) -> Double {
        (range.lowerBound + range.upperBound) / 2
    }

    /// Temperature, Dehaze, k1, and k2 stay where they are.
    static func resets(title: String) -> Bool {
        title != "Temperature" && title != "Dehaze" && title != "k1" && title != "k2"
    }
}

/// AppKit slider so a double-click on the knob can be told from a drag.
struct InspectorSlider: NSViewRepresentable {
    var value: Double
    var range: ClosedRange<Double>
    var onChange: (Double) -> Void
    var onEditingChanged: (Bool) -> Void
    var onReset: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> ResetSlider {
        let slider = ResetSlider()
        slider.minValue = range.lowerBound
        slider.maxValue = range.upperBound
        slider.doubleValue = value
        slider.isContinuous = true
        slider.target = context.coordinator
        slider.action = #selector(Coordinator.valueChanged(_:))
        slider.onEditingChanged = { [weak coordinator = context.coordinator] editing in
            coordinator?.editingChanged(editing)
        }
        slider.onReset = { [weak coordinator = context.coordinator] in
            coordinator?.reset()
        }
        return slider
    }

    func updateNSView(_ slider: ResetSlider, context: Context) {
        context.coordinator.parent = self
        slider.minValue = range.lowerBound
        slider.maxValue = range.upperBound
        if !context.coordinator.tracking {
            slider.doubleValue = value
        }
        slider.onEditingChanged = { [weak coordinator = context.coordinator] editing in
            coordinator?.editingChanged(editing)
        }
        slider.onReset = { [weak coordinator = context.coordinator] in
            coordinator?.reset()
        }
    }

    final class Coordinator: NSObject {
        var parent: InspectorSlider
        var tracking = false

        init(_ parent: InspectorSlider) {
            self.parent = parent
        }

        @objc func valueChanged(_ sender: NSSlider) {
            let next = sender.doubleValue
            // A view update can deliver the value the slider already shows. That echo
            // rewrote the draft and started another repair pass.
            guard abs(next - parent.value) > 0.000_000_1 else { return }
            parent.onChange(next)
        }

        func editingChanged(_ editing: Bool) {
            tracking = editing
            parent.onEditingChanged(editing)
        }

        func reset() {
            parent.onReset?()
        }
    }
}

final class ResetSlider: NSSlider {
    var onEditingChanged: ((Bool) -> Void)?
    var onReset: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount >= 2, onReset != nil, knobHitRect.contains(point) {
            onReset?()
            return
        }
        onEditingChanged?(true)
        super.mouseDown(with: event)
        onEditingChanged?(false)
    }

    private var knobHitRect: NSRect {
        guard let cell = cell as? NSSliderCell else { return bounds }
        return cell.knobRect(flipped: isFlipped).insetBy(dx: -4, dy: -4)
    }
}
