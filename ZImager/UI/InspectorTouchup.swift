import SwiftUI

/// Dust, scratch, and red-eye repair. Spot and Red Eye stay on until clicked again.
struct InspectorTouchup: View {
    @Bindable var model: EditorModel
    @Binding var collapsed: Bool
    @Binding var zaiOpen: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            InspectorPanelHeader(title: "Touchup", collapsed: collapsed) { collapsed.toggle() }
            if !collapsed {
            HStack(spacing: 8) {
                Button("Dust") { model.removeDust() }
                    .buttonStyle(LibraryPushButtonStyle())
                    .disabled(model.proxy == nil)
                    .accessibilityIdentifier("Dust")
                    .help("Finds dust and blends it into the surrounding photo.")
                Button("Scratches") { model.removeScratches() }
                    .buttonStyle(LibraryPushButtonStyle())
                    .disabled(model.proxy == nil)
                    .accessibilityIdentifier("Scratches")
                    .help("Finds scratches and blends them into the surrounding photo.")
                Button("Red Eye") { model.toggleCanvasTool(.redEye) }
                    .buttonStyle(LibraryPushButtonStyle())
                    .toolToggleBorder(active: model.canvasTool == .redEye)
                    .disabled(model.proxy == nil)
                    .accessibilityIdentifier("Red Eye")
                    .accessibilityAddTraits(model.canvasTool == .redEye ? .isSelected : [])
                    .help("Click the red in each eye. Click Red Eye again to leave.")
                Button("ZAI") { zaiOpen.toggle() }
                    .buttonStyle(LibraryPushButtonStyle())
                    .toolToggleBorder(active: zaiOpen)
                    .disabled(model.proxy == nil || model.showsPDFPicker || model.showsVideo)
                    .accessibilityIdentifier("ZAI")
                    .help("Edits this photo with Grok and saves a new file beside it. A flattened TIFF is sent when this photo has one.")
            }
            HStack(spacing: 8) {
                Button("Spot") { model.toggleCanvasTool(.dustSpot) }
                    .buttonStyle(LibraryPushButtonStyle())
                    .toolToggleBorder(active: model.canvasTool.repairsByHand)
                    .disabled(model.proxy == nil)
                    .accessibilityIdentifier("Spot")
                    .accessibilityAddTraits(model.canvasTool.repairsByHand ? .isSelected : [])
                    .help("Click a speck. Drag along a scratch. More clicks wait in a list of \(TouchupQueue.cap). Click Spot again to leave.")
            }
            if let left = model.touchupSpotsLeftLabel {
                Text(left)
                    .font(.body)
                    .foregroundStyle(ChromePalette.muted)
                    .accessibilityIdentifier("Spots left")
            }
            InspectorFieldRow(
                title: "Size",
                readout: "\(Int(model.touchupBrushDiameter.rounded())) px",
                value: model.touchupBrushDiameter,
                range: 8...200,
                onStep: { model.touchupBrushDiameter = $0 }
            ) {
                InspectorSlider(
                    value: model.touchupBrushDiameter,
                    range: 8...200,
                    onChange: { model.touchupBrushDiameter = $0 },
                    onEditingChanged: { _ in },
                    onReset: { model.touchupBrushDiameter = 48 }
                )
                .inspectorControlHeight()
                .accessibilityLabel("Touchup size")
                .help("Diameter of the Spot and Scratch circle. Double-click the knob to restore 48 px.")
            }
            .disabled(model.proxy == nil)
            amountSlider("Dust", modelID: InpaintModel.dust)
            amountSlider("Scratches", modelID: InpaintModel.scratch)
            }
        }
        .padding(EdgeInsets(
            top: InspectorMetrics.panelTopPadding,
            leading: 16,
            bottom: InspectorMetrics.panelBottomPadding,
            trailing: 16
        ))
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(ChromePalette.panel)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("Touchup")
    }

    private func amountSlider(_ title: String, modelID: String) -> some View {
        let value = model.touchupStrength(modelID: modelID)
        return InspectorFieldRow(
            title: title,
            readout: "\(Int((value * 100).rounded()))%",
            value: value,
            range: 0...1,
            onStep: { next in
                model.beginTouchupStrength(modelID: modelID)
                model.setTouchupStrength(modelID: modelID, next)
                model.endTouchupStrength(modelID: modelID)
            }
        ) {
            InspectorSlider(
                value: value,
                range: 0...1,
                onChange: { model.setTouchupStrength(modelID: modelID, $0) },
                onEditingChanged: { editing in
                    if editing {
                        model.beginTouchupStrength(modelID: modelID)
                    } else {
                        model.endTouchupStrength(modelID: modelID)
                    }
                },
                onReset: { model.resetTouchupStrength(modelID: modelID) }
            )
            .inspectorControlHeight()
            .accessibilityLabel("\(title) amount")
            .help("Double-click the knob to restore the full repair.")
        }
        .disabled(!model.hasTouchup(modelID) || model.touchupBusy)
    }
}
