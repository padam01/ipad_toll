import SwiftUI
import UIKit

// MARK: - Floating Blender Numpad & QWERTY Keyboard

struct FloatingNumpadView: View {
    let onKeyCombo: ([Int]) -> Void
    let onSendUnicodeText: (String) -> Void
    let onClose: () -> Void

    private enum PadMode: String, CaseIterable {
        case numpad = "Numpad"
        case qwerty = "QWERTY"
    }

    @State private var padMode: PadMode = .numpad
    @State private var showTextInput = false
    @State private var textBuffer: String = ""
    @State private var positionOffset: CGSize = .zero
    @GestureState private var dragDelta: CGSize = .zero
    @State private var shiftOn = false
    @State private var ctrlOn = false
    @State private var altOn = false
    @State private var winOn = false

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Image(systemName: "line.3.horizontal")
                    .font(.caption.weight(.bold))
                    .foregroundColor(.secondary)
                Text(padMode == .numpad ? "Numpad" : "QWERTY billentyűzet")
                    .font(.caption.weight(.bold))
                Spacer()
                Button {
                    withAnimation(.easeOut(duration: 0.15)) {
                        showTextInput.toggle()
                    }
                } label: {
                    Label("Szövegbevitel", systemImage: showTextInput ? "keyboard.chevron.compact.down" : "text.cursor")
                        .font(.caption2.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .tint(showTextInput ? .cyan : .secondary)

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
            .gesture(padDragGesture)

            Picker("Billentyűzet", selection: $padMode) {
                ForEach(PadMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            if showTextInput {
                HStack(spacing: 6) {
                    TextField("Szöveg küldése PC-re...", text: $textBuffer)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                        .onSubmit { flushText() }

                    Button("Küld") {
                        flushText()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(textBuffer.isEmpty)
                }
            }

            if padMode == .numpad {
                numpadBody
            } else {
                qwertyBody
            }
        }
        .padding(12)
        .frame(width: padMode == .qwerty ? 540 : 276)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.white.opacity(0.2), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.5), radius: 14, x: 0, y: 6)
        .offset(
            x: positionOffset.width + dragDelta.width,
            y: positionOffset.height + dragDelta.height
        )
    }

    /// Global space stays put while the pad moves, so the drag does not chase its own offset.
    private var padDragGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .updating($dragDelta) { value, state, _ in
                state = value.translation
            }
            .onEnded { value in
                positionOffset.width += value.translation.width
                positionOffset.height += value.translation.height
            }
    }

    private var numpadBody: some View {
        VStack(spacing: 8) {
            HStack(spacing: 5) {
                numKey("G", vks: [0x47], tint: .orange)
                numKey("R", vks: [0x52], tint: .orange)
                numKey("S", vks: [0x53], tint: .orange)
                numKey("X", vks: [0x58], tint: .red)
                numKey("Y", vks: [0x59], tint: .green)
                numKey("Z", vks: [0x5A], tint: .blue)
            }
            HStack(spacing: 5) {
                numKey("Tab", vks: [0x09], tint: .purple)
                numKey("Esc", vks: [0x1B], tint: .red)
                numKey("F", vks: [0x46], tint: .cyan)
                numKey("Space", vks: [0x20], tint: .cyan)
            }
            HStack(spacing: 5) {
                numKey("7\nTop", vks: [0x67])
                numKey("8", vks: [0x68])
                numKey("9", vks: [0x69])
                numKey("⌫", vks: [0x08], tint: .orange)
            }
            HStack(spacing: 5) {
                numKey("4", vks: [0x64])
                numKey("5\nOrt", vks: [0x65])
                numKey("6", vks: [0x66])
                numKey("-", vks: [0x6D], tint: .cyan)
            }
            HStack(spacing: 5) {
                numKey("1\nFrt", vks: [0x61])
                numKey("2", vks: [0x62])
                numKey("3\nRgt", vks: [0x63])
                numKey(".", vks: [0x6E], tint: .cyan)
            }
            HStack(spacing: 5) {
                numKey("0\nCam", vks: [0x60], wide: true)
                numKey("Enter", vks: [0x0D], tint: .green, wide: true)
            }
        }
    }

    private var qwertyBody: some View {
        VStack(spacing: 5) {
            qwertyRow(["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"])
            qwertyRow(["Q", "W", "E", "R", "T", "Y", "U", "I", "O", "P"])
            qwertyRow(["A", "S", "D", "F", "G", "H", "J", "K", "L"])
            qwertyRow(["Z", "X", "C", "V", "B", "N", "M", ",", "."])
            HStack(spacing: 5) {
                modifierKey("Shift", active: shiftOn) { shiftOn.toggle() }
                modifierKey("Ctrl", active: ctrlOn) { ctrlOn.toggle() }
                modifierKey("Alt", active: altOn) { altOn.toggle() }
                modifierKey("Win", active: winOn) { winOn.toggle() }
                qwertyCharKey("Space", literal: " ", wide: true)
                numKey("⌫", vks: combo(for: 0x08), tint: .orange)
                numKey("Enter", vks: combo(for: 0x0D), tint: .green)
            }
            HStack(spacing: 5) {
                numKey("Tab", vks: combo(for: 0x09), tint: .purple)
                numKey("Esc", vks: combo(for: 0x1B), tint: .red)
                qwertyCharKey("-", literal: "-")
                qwertyCharKey("=", literal: "=")
                qwertyCharKey("/", literal: "/")
                qwertyCharKey(";", literal: ";")
            }
        }
    }

    private func qwertyRow(_ keys: [String]) -> some View {
        HStack(spacing: 4) {
            ForEach(keys, id: \.self) { key in
                qwertyCharKey(shiftOn ? key.uppercased() : key.lowercased(), literal: key)
            }
        }
    }

    private func qwertyCharKey(_ title: String, literal: String, wide: Bool = false) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            emitQwerty(literal)
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: wide ? .infinity : nil)
    }

    private func modifierKey(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background((active ? Color.cyan : Color.white).opacity(active ? 0.35 : 0.14), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    private func emitQwerty(_ literal: String) {
        let vk = MacroKeyCatalog.vk(forCharacter: literal) ?? (literal == " " ? 0x20 : 0)
        let isLetter = literal.count == 1 && (literal.first?.isLetter == true)
        if ctrlOn || altOn || winOn || literal == " " || (shiftOn && !isLetter) {
            if vk != 0 {
                onKeyCombo(combo(for: vk))
            }
        } else if shiftOn {
            onSendUnicodeText(literal.uppercased())
        } else {
            onSendUnicodeText(literal.lowercased())
        }
        if ctrlOn || altOn || winOn {
            ctrlOn = false
            altOn = false
            winOn = false
            shiftOn = false
        }
    }

    private func combo(for vk: Int) -> [Int] {
        MacroKeyCatalog.combo(ctrl: ctrlOn, shift: shiftOn, alt: altOn, win: winOn, keyVk: vk)
    }

    private func flushText() {
        guard !textBuffer.isEmpty else { return }
        onSendUnicodeText(textBuffer)
        textBuffer = ""
    }

    private func numKey(_ title: String, vks: [Int], tint: Color = .white, wide: Bool = false) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onKeyCombo(vks)
        } label: {
            Text(title)
                .font(.system(size: 11, weight: .bold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(tint.opacity(tint == .white ? 0.14 : 0.28), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(tint.opacity(0.45), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .frame(maxWidth: wide ? .infinity : nil)
    }
}

// MARK: - Dynamic 8-Slice Radial Pie Menu

struct RadialPieMenuView: View {
    let slices: [CustomPieSlice]
    let activeBuiltIns: Set<PieBuiltInAction>
    let center: CGPoint
    let containerSize: CGSize
    let onSelect: (CustomPieSlice) -> Void
    let onDismiss: () -> Void

    private let outerRadius: CGFloat = 132
    private let innerRadius: CGFloat = 38

    private var clampedCenter: CGPoint {
        let pad = outerRadius + 16
        let cx = max(pad, min(max(pad, containerSize.width - pad), center.x))
        let cy = max(pad, min(max(pad, containerSize.height - pad), center.y))
        return CGPoint(x: cx, y: cy)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.28)
                .ignoresSafeArea()
                .onTapGesture { onDismiss() }

            ZStack {
                Circle()
                    .fill(.ultraThinMaterial)
                    .frame(width: outerRadius * 2, height: outerRadius * 2)
                    .overlay(Circle().stroke(Color.white.opacity(0.22), lineWidth: 1.5))
                    .shadow(color: .black.opacity(0.55), radius: 18)

                ForEach(Array(slices.prefix(8).enumerated()), id: \.element.id) { idx, slice in
                    let angle = (Double(idx) / Double(max(1, min(8, slices.count)))) * 2.0 * .pi - (.pi / 2.0)
                    let r = (outerRadius + innerRadius) * 0.53
                    let dx = cos(angle) * r
                    let dy = sin(angle) * r
                    let isActive = isSliceActive(slice)

                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        onSelect(slice)
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: slice.icon)
                                .font(.system(size: 15, weight: .bold))
                            Text(slice.title)
                                .font(.system(size: 10, weight: .bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        .foregroundColor(.white)
                        .frame(width: 66, height: 48)
                        .background(
                            slice.color.opacity(isActive ? 0.52 : 0.28),
                            in: RoundedRectangle(cornerRadius: 12)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(isActive ? Color.white : slice.color.opacity(0.75), lineWidth: isActive ? 1.8 : 1.1)
                        )
                        .shadow(color: isActive ? slice.color.opacity(0.55) : .clear, radius: 6)
                    }
                    .buttonStyle(.plain)
                    .offset(x: dx, y: dy)
                }

                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: innerRadius * 1.7, height: innerRadius * 1.7)
                        .background(Color.black.opacity(0.65), in: Circle())
                        .overlay(Circle().stroke(Color.white.opacity(0.3), lineWidth: 1.2))
                }
                .buttonStyle(.plain)
            }
            .position(clampedCenter)
        }
    }

    private func isSliceActive(_ slice: CustomPieSlice) -> Bool {
        if case .builtIn(let action) = slice.action {
            return activeBuiltIns.contains(action)
        }
        return false
    }
}

// MARK: - Interactive Region Crop ("Csak vászon") Overlay

struct RegionCropOverlayView: View {
    let initialCrop: CropRect
    let videoAspect: CGFloat
    let videoFillsScreen: Bool
    let zoomScale: CGFloat
    let panOffset: CGSize
    let onApply: (CropRect) -> Void
    let onResetFull: () -> Void
    let onCancel: () -> Void

    @State private var subCrop: CropRect
    @State private var moveOrigin: CropRect? = nil

    init(
        initialCrop: CropRect,
        videoAspect: CGFloat,
        videoFillsScreen: Bool,
        zoomScale: CGFloat,
        panOffset: CGSize,
        onApply: @escaping (CropRect) -> Void,
        onResetFull: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.initialCrop = initialCrop
        self.videoAspect = videoAspect
        self.videoFillsScreen = videoFillsScreen
        self.zoomScale = zoomScale
        self.panOffset = panOffset
        self.onApply = onApply
        self.onResetFull = onResetFull
        self.onCancel = onCancel
        _subCrop = State(
            initialValue: initialCrop.isFull
                ? CropRect(x: 0.15, y: 0.10, w: 0.70, h: 0.80)
                : CropRect(x: 0.04, y: 0.04, w: 0.92, h: 0.92)
        )
    }

    var body: some View {
        GeometryReader { geo in
            let vRect = displayedVideoRect(in: geo.size)
            let selRect = CGRect(
                x: vRect.minX + subCrop.x * vRect.width,
                y: vRect.minY + subCrop.y * vRect.height,
                width: subCrop.w * vRect.width,
                height: subCrop.h * vRect.height
            )
            let composedCrop = initialCrop.composed(withSubCrop: subCrop)

            ZStack {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()

                // Selection box mapped onto actual displayed video rect
                Rectangle()
                    .fill(Color.cyan.opacity(0.14))
                    .frame(width: selRect.width, height: selRect.height)
                    .overlay(Rectangle().stroke(Color.cyan, lineWidth: 2.5))
                    .position(x: selRect.midX, y: selRect.midY)
                    .gesture(
                        DragGesture()
                            .onChanged { val in
                                if moveOrigin == nil { moveOrigin = subCrop }
                                let origin = moveOrigin ?? subCrop
                                let dx = val.translation.width / max(1, vRect.width)
                                let dy = val.translation.height / max(1, vRect.height)
                                var next = origin
                                next.x = max(0, min(1.0 - origin.w, origin.x + dx))
                                next.y = max(0, min(1.0 - origin.h, origin.y + dy))
                                subCrop = next.clamped()
                            }
                            .onEnded { _ in
                                moveOrigin = nil
                            }
                    )

                // Top-left handle
                cropHandle(at: clampedHandlePoint(CGPoint(x: selRect.minX, y: selRect.minY), in: geo.size)) { pt in
                    let nx = max(0, min(subCrop.x + subCrop.w - 0.15, (pt.x - vRect.minX) / max(1, vRect.width)))
                    let ny = max(0, min(subCrop.y + subCrop.h - 0.15, (pt.y - vRect.minY) / max(1, vRect.height)))
                    let right = subCrop.x + subCrop.w
                    let bottom = subCrop.y + subCrop.h
                    subCrop = CropRect(x: nx, y: ny, w: right - nx, h: bottom - ny).clamped()
                }

                // Bottom-right handle
                cropHandle(at: clampedHandlePoint(CGPoint(x: selRect.maxX, y: selRect.maxY), in: geo.size)) { pt in
                    let right = max(subCrop.x + 0.15, min(1.0, (pt.x - vRect.minX) / max(1, vRect.width)))
                    let bottom = max(subCrop.y + 0.15, min(1.0, (pt.y - vRect.minY) / max(1, vRect.height)))
                    subCrop = CropRect(x: subCrop.x, y: subCrop.y, w: right - subCrop.x, h: bottom - subCrop.y).clamped()
                }

                // Controls bar
                VStack {
                    Spacer()
                    HStack(spacing: 12) {
                        Text(String(format: "Kivágás: %.0f%% × %.0f%%", composedCrop.w * 100, composedCrop.h * 100))
                            .font(.caption.monospaced().bold())
                            .foregroundColor(.white)

                        Button("Teljes képernyő") {
                            onResetFull()
                        }
                        .buttonStyle(.bordered)

                        Button("Mégse") {
                            onCancel()
                        }
                        .buttonStyle(.bordered)

                        Button("Alkalmaz") {
                            onApply(composedCrop)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(12)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 24)
                }
            }
            .coordinateSpace(name: "cropSpace")
        }
    }

    private func displayedVideoRect(in stage: CGSize) -> CGRect {
        let sw = max(1, stage.width)
        let sh = max(1, stage.height)
        let aspect = max(0.1, videoAspect)
        let stageRatio = sw / sh
        let rx: CGFloat, ry: CGFloat, rw: CGFloat, rh: CGFloat

        if videoFillsScreen {
            if aspect > stageRatio {
                rh = sh
                rw = sh * aspect
                rx = (sw - rw) / 2.0
                ry = 0
            } else {
                rw = sw
                rh = sw / aspect
                rx = 0
                ry = (sh - rh) / 2.0
            }
        } else if aspect > stageRatio {
            rw = sw
            rh = sw / aspect
            rx = 0
            ry = (sh - rh) / 2.0
        } else {
            rh = sh
            rw = sh * aspect
            rx = (sw - rw) / 2.0
            ry = 0
        }

        let cx = sw / 2.0
        let cy = sh / 2.0
        let vx = cx + (rx - cx) * zoomScale + panOffset.width
        let vy = cy + (ry - cy) * zoomScale + panOffset.height
        return CGRect(x: vx, y: vy, width: rw * zoomScale, height: rh * zoomScale)
    }

    private func clampedHandlePoint(_ pt: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(
            x: max(18, min(max(18, size.width - 18), pt.x)),
            y: max(18, min(max(18, size.height - 18), pt.y))
        )
    }

    private func cropHandle(at point: CGPoint, onDrag: @escaping (CGPoint) -> Void) -> some View {
        Circle()
            .fill(Color.cyan)
            .frame(width: 28, height: 28)
            .overlay(Circle().stroke(Color.white, lineWidth: 2.5))
            .shadow(radius: 4)
            .position(point)
            .gesture(
                DragGesture(coordinateSpace: .named("cropSpace"))
                    .onChanged { value in
                        onDrag(value.location)
                    }
            )
    }
}

// MARK: - Interactive 3-Point Pressure Curve Editor + Live Pencil Test Pad

/// Locks the settings Form scroll and the sheet pull-down so a pencil stroke is not cancelled.
private enum AncestorScrollLock {
    static func setEnabled(_ enabled: Bool, from view: UIView) {
        var current: UIView? = view.superview
        while let node = current {
            if let scroll = node as? UIScrollView {
                scroll.isScrollEnabled = enabled
                scroll.panGestureRecognizer.isEnabled = enabled
            }
            if !(node is UIScrollView) {
                for gesture in node.gestureRecognizers ?? [] where gesture is UIPanGestureRecognizer {
                    gesture.isEnabled = enabled
                }
            }
            current = node.superview
        }

        var responder: UIResponder? = view
        while let current = responder {
            if let controller = current as? UIViewController {
                controller.isModalInPresentation = !enabled
            }
            responder = current.next
        }
    }
}

private struct ParentScrollLock: UIViewRepresentable {
    var locked: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        guard context.coordinator.locked != locked else { return }
        context.coordinator.locked = locked
        AncestorScrollLock.setEnabled(!locked, from: uiView)
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        AncestorScrollLock.setEnabled(true, from: uiView)
    }

    final class Coordinator {
        var locked = false
    }
}

struct PressureCurveEditorView: View {
    @Binding var curve: PressureCurveConfig
    var onInteractionLock: (Bool) -> Void = { _ in }
    @State private var liveRawPressure: CGFloat = 0
    @State private var liveMappedPressure: CGFloat = 0
    @State private var curveDragActive = false
    @State private var pressurePadActive = false
    @State private var clearTrigger = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button("Puha") { curve = .soft; curve.save() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("Lineáris") { curve = .linear; curve.save() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("Kemény") { curve = .firm; curve.save() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Spacer()
                Text(String(format: "Teszt: %.0f%% → %.0f%%", liveRawPressure * 100, liveMappedPressure * 100))
                    .font(.caption.monospaced())
                    .foregroundColor(.cyan)
            }

            // Interactive curve canvas with axis markings
            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let h = max(1, geo.size.height)

                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.black.opacity(0.35))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.15), lineWidth: 1))

                    Path { p in
                        for step in [0.25, 0.5, 0.75] {
                            p.move(to: CGPoint(x: w * step, y: 0))
                            p.addLine(to: CGPoint(x: w * step, y: h))
                            p.move(to: CGPoint(x: 0, y: h * step))
                            p.addLine(to: CGPoint(x: w, y: h * step))
                        }
                    }
                    .stroke(Color.white.opacity(0.1), lineWidth: 0.75)

                    Path { p in
                        p.move(to: CGPoint(x: 0, y: h))
                        p.addLine(to: CGPoint(x: w, y: 0))
                    }
                    .stroke(Color.white.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

                    Path { p in
                        let samples = 48
                        for i in 0...samples {
                            let x = CGFloat(i) / CGFloat(samples)
                            let y = curve.evaluate(x)
                            let pt = CGPoint(x: x * w, y: (1.0 - y) * h)
                            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                        }
                    }
                    .stroke(Color.cyan, lineWidth: 2.5)

                    // Subtle axis markings
                    VStack {
                        HStack {
                            Text("100%")
                                .font(.system(size: 9).monospaced())
                                .foregroundColor(.secondary)
                            Spacer()
                        }
                        Spacer()
                        HStack {
                            Text("0%")
                                .font(.system(size: 9).monospaced())
                                .foregroundColor(.secondary)
                            Spacer()
                            Text("Bemenet → 100%")
                                .font(.system(size: 9).monospaced())
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(6)
                    .allowsHitTesting(false)

                    controlHandle(x: curve.p1x, y: curve.p1y, w: w, h: h, xRange: 0.08...0.42) { nx, ny in
                        curve.p1x = nx; curve.p1y = ny; curve.save()
                    }
                    controlHandle(x: curve.p2x, y: curve.p2y, w: w, h: h, xRange: 0.30...0.70) { nx, ny in
                        curve.p2x = nx; curve.p2y = ny; curve.save()
                    }
                    controlHandle(x: curve.p3x, y: curve.p3y, w: w, h: h, xRange: 0.58...0.92) { nx, ny in
                        curve.p3x = nx; curve.p3y = ny; curve.save()
                    }
                }
            }
            .frame(height: 150)
            .coordinateSpace(name: "curveSpace")

            // Live Apple Pencil test pad with Clear button & markings
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Élő nyomás-tesztmező (rajzolj ide Apple Pencillel):")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button("Törlés") {
                        clearTrigger += 1
                        liveRawPressure = 0
                        liveMappedPressure = 0
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                ZStack {
                    PressureTestPadRepresentable(
                        curve: curve,
                        clearTrigger: clearTrigger,
                        onSample: { raw, mapped in
                            liveRawPressure = raw
                            liveMappedPressure = mapped
                        },
                        onStrokeActive: { active in
                            pressurePadActive = active
                        }
                    )
                    VStack {
                        HStack {
                            Text("Vékony (0%) → Vastag (100%)")
                                .font(.system(size: 9).monospaced())
                                .foregroundColor(.secondary.opacity(0.75))
                            Spacer()
                        }
                        Spacer()
                    }
                    .padding(6)
                    .allowsHitTesting(false)
                }
                .frame(height: 128)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.cyan.opacity(0.4), lineWidth: 1))
            }
        }
        .padding(.vertical, 4)
        .background(ParentScrollLock(locked: curveDragActive || pressurePadActive))
        .onChange(of: curveDragActive) { _ in
            onInteractionLock(curveDragActive || pressurePadActive)
        }
        .onChange(of: pressurePadActive) { _ in
            onInteractionLock(curveDragActive || pressurePadActive)
        }
        .onDisappear {
            onInteractionLock(false)
        }
    }

    private func controlHandle(
        x: Double,
        y: Double,
        w: CGFloat,
        h: CGFloat,
        xRange: ClosedRange<Double>,
        onMove: @escaping (Double, Double) -> Void
    ) -> some View {
        Circle()
            .fill(Color.cyan)
            .frame(width: 22, height: 22)
            .overlay(Circle().stroke(Color.white, lineWidth: 2))
            .position(x: x * w, y: (1.0 - y) * h)
            .highPriorityGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("curveSpace"))
                    .onChanged { val in
                        curveDragActive = true
                        let nx = max(xRange.lowerBound, min(xRange.upperBound, Double(val.location.x / w)))
                        let ny = max(0.0, min(1.0, 1.0 - Double(val.location.y / h)))
                        onMove(nx, ny)
                    }
                    .onEnded { _ in
                        curveDragActive = false
                    }
            )
    }
}

private struct PressureTestPadRepresentable: UIViewRepresentable {
    let curve: PressureCurveConfig
    let clearTrigger: Int
    let onSample: (CGFloat, CGFloat) -> Void
    let onStrokeActive: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PressureTestPadUIView {
        let v = PressureTestPadUIView()
        v.curve = curve
        v.onSample = onSample
        v.onStrokeActive = onStrokeActive
        context.coordinator.lastClearTrigger = clearTrigger
        return v
    }

    func updateUIView(_ uiView: PressureTestPadUIView, context: Context) {
        uiView.curve = curve
        uiView.onSample = onSample
        uiView.onStrokeActive = onStrokeActive
        if context.coordinator.lastClearTrigger != clearTrigger {
            context.coordinator.lastClearTrigger = clearTrigger
            uiView.clearStrokes()
        }
    }

    final class Coordinator {
        var lastClearTrigger = 0
    }
}

private final class PressureTestPadUIView: UIView {
    var curve: PressureCurveConfig = .linear
    var onSample: ((CGFloat, CGFloat) -> Void)?

    private struct Segment {
        let from: CGPoint
        let to: CGPoint
        let width: CGFloat
    }

    var onStrokeActive: ((Bool) -> Void)?

    private var segments: [Segment] = []
    private var lastPoint: CGPoint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.black.withAlphaComponent(0.35)
        isMultipleTouchEnabled = false
        isExclusiveTouch = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        backgroundColor = UIColor.black.withAlphaComponent(0.35)
        isExclusiveTouch = true
    }

    func clearStrokes() {
        segments.removeAll()
        lastPoint = nil
        setNeedsDisplay()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            endStrokeLock()
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        AncestorScrollLock.setEnabled(false, from: self)
        onStrokeActive?(true)
        segments.removeAll()
        lastPoint = touch.preciseLocation(in: self)
        report(touch)
        setNeedsDisplay()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        let list = event?.coalescedTouches(for: touch) ?? [touch]
        for t in list {
            let pt = t.preciseLocation(in: self)
            let (_, mapped) = report(t)
            if let prev = lastPoint {
                segments.append(Segment(from: prev, to: pt, width: max(1.2, mapped * 16.0)))
            }
            lastPoint = pt
        }
        if segments.count > 400 {
            segments.removeFirst(segments.count - 400)
        }
        setNeedsDisplay()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        lastPoint = nil
        endStrokeLock()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        lastPoint = nil
        endStrokeLock()
    }

    private func endStrokeLock() {
        AncestorScrollLock.setEnabled(true, from: self)
        onStrokeActive?(false)
    }

    @discardableResult
    private func report(_ touch: UITouch) -> (CGFloat, CGFloat) {
        // Uniform 1.0 when hardware pressure is not supported on this device/stylus.
        let raw: CGFloat = (touch.type == .pencil && touch.maximumPossibleForce > 0)
            ? min(1.0, max(0.001, touch.force / touch.maximumPossibleForce))
            : 1.0
        let mapped = raw >= 1.0 ? 1.0 : curve.evaluate(raw)
        onSample?(raw, mapped)
        return (raw, mapped)
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.setLineCap(.round)
        ctx.setStrokeColor(UIColor.systemCyan.cgColor)
        for seg in segments {
            ctx.setLineWidth(seg.width)
            ctx.move(to: seg.from)
            ctx.addLine(to: seg.to)
            ctx.strokePath()
        }
    }
}

// MARK: - Unified Key Combo Selector Helper

private struct ComboEditorControls: View {
    @Binding var ctrl: Bool
    @Binding var shift: Bool
    @Binding var alt: Bool
    @Binding var win: Bool
    @Binding var selectedKeyIndex: Int
    @State private var typedKeyText: String = ""

    var currentCombo: [Int] {
        let vk = MacroKeyCatalog.keys.indices.contains(selectedKeyIndex)
            ? MacroKeyCatalog.keys[selectedKeyIndex].vk
            : 0x46
        return MacroKeyCatalog.combo(ctrl: ctrl, shift: shift, alt: alt, win: win, keyVk: vk)
    }

    var body: some View {
        Toggle("Ctrl", isOn: $ctrl)
        Toggle("Shift", isOn: $shift)
        Toggle("Alt", isOn: $alt)
        Toggle("Win", isOn: $win)

        Picker("Billentyű", selection: $selectedKeyIndex) {
            ForEach(MacroKeyCatalog.keys.indices, id: \.self) { idx in
                Text(MacroKeyCatalog.keys[idx].name).tag(idx)
            }
        }
        .onChange(of: selectedKeyIndex) { idx in
            if MacroKeyCatalog.keys.indices.contains(idx) {
                let name = MacroKeyCatalog.keys[idx].name
                if typedKeyText.caseInsensitiveCompare(name) != .orderedSame {
                    typedKeyText = ""
                }
            }
        }

        TextField("Gyorskeresés (pl. Q, B, F5, Space)", text: $typedKeyText)
            .textInputAutocapitalization(.characters)
            .autocorrectionDisabled(true)
            .onChange(of: typedKeyText) { value in
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, let vk = MacroKeyCatalog.vk(forCharacter: trimmed),
                      let idx = MacroKeyCatalog.keys.firstIndex(where: { $0.vk == vk }) else {
                    return
                }
                if selectedKeyIndex != idx {
                    selectedKeyIndex = idx
                }
            }

        Text("Kombináció: \(ExpressKeyStore.describeCombo(currentCombo))")
            .font(.caption.monospaced())
            .foregroundColor(.cyan)
    }
}

// MARK: - ExpressKey Editor View (Navigated inside Settings NavigationStack)

struct ExpressKeyEditorView: View {
    let profileId: String
    let profileTitle: String
    let blenderMode: BlenderWorkspaceMode
    @ObservedObject var store: ExpressKeyStore

    @State private var items: [CustomExpressKey] = []
    @State private var newLabel: String = ""
    @State private var newIsHold: Bool = false
    @State private var newIsModal: Bool = false
    @State private var modCtrl = false
    @State private var modShift = false
    @State private var modAlt = false
    @State private var modWin = false
    @State private var selectedKeyIndex = 5 // F

    private var profileQuickMacros: [(label: String, ctrl: Bool, shift: Bool, alt: Bool, win: Bool, key: String)] {
        if profileId == AppProfile.blender.rawValue {
            return [
                ("Méret (F)", false, false, false, false, "F"),
                ("Erő (Shift+F)", false, true, false, false, "F"),
                ("Alt+Q", false, false, true, false, "Q"),
                ("Ctrl+B", true, false, false, false, "B")
            ]
        }
        if profileId == AppProfile.krita.rawValue || profileId == AppProfile.photoshop.rawValue {
            return [
                ("Kisebb [", false, false, false, false, "["),
                ("Nagyobb ]", false, false, false, false, "]"),
                ("Mentés", true, false, false, false, "S"),
                ("Undo", true, false, false, false, "Z")
            ]
        }
        if profileId == AppProfile.zbrush.rawValue {
            return [
                ("Méret (S)", false, false, false, false, "S"),
                ("PolyF", false, true, false, false, "F"),
                ("Solo", false, true, false, false, "S"),
                ("Frame (F)", false, false, false, false, "F")
            ]
        }
        return [
            ("Esc", false, false, false, false, "Esc"),
            ("Enter", false, false, false, false, "Enter"),
            ("Delete", false, false, false, false, "Delete"),
            ("Undo", true, false, false, false, "Z")
        ]
    }

    var body: some View {
        Form {
            Section("Aktív profil: \(profileTitle)") {
                ForEach($items) { $item in
                    NavigationLink {
                        ExpressKeyDetailEditorView(item: $item)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.label)
                                    .font(.body.weight(.semibold))
                                Text(ExpressKeyStore.describeCombo(item.vks))
                                    .font(.caption2.monospaced())
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Text(item.isHold ? "Hold" : (item.isModal ? "Modal" : "Tap"))
                                .font(.caption.monospaced())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.cyan.opacity(0.16), in: Capsule())
                        }
                    }
                }
                .onDelete { offsets in
                    items.remove(atOffsets: offsets)
                }
                .onMove { source, dest in
                    items.move(fromOffsets: source, toOffset: dest)
                }
            }

            Section("Új gomb hozzáadása") {
                TextField("Gomb felirata (pl. Mentés)", text: $newLabel)

                ComboEditorControls(
                    ctrl: $modCtrl,
                    shift: $modShift,
                    alt: $modAlt,
                    win: $modWin,
                    selectedKeyIndex: $selectedKeyIndex
                )

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(profileQuickMacros, id: \.label) { macro in
                            Button(macro.label) {
                                applyQuickMacro(
                                    label: macro.label,
                                    ctrl: macro.ctrl,
                                    shift: macro.shift,
                                    alt: macro.alt,
                                    win: macro.win,
                                    key: macro.key
                                )
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }

                Toggle("Tartás (Hold) mód", isOn: $newIsHold)
                Toggle("Modális húzás (pl. Blender F)", isOn: $newIsModal)
                    .disabled(newIsHold)

                Button("Hozzáadás") {
                    addPendingKey()
                }
                .buttonStyle(.borderedProminent)
            }

            Section {
                Button(
                    AppProfile(rawValue: profileId) == nil
                        ? "Egyedi profil gombjainak alaphelyzetbe állítása"
                        : "Alapértelmezett gombok visszaállítása",
                    role: .destructive
                ) {
                    store.resetToDefaults(forProfileId: profileId, blenderMode: blenderMode)
                    items = store.keys(forProfileId: profileId, blenderMode: blenderMode)
                }
            }
        }
        .navigationTitle("ExpressKeys Szerkesztő")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                EditButton()
            }
        }
        .onAppear {
            items = store.keys(forProfileId: profileId, blenderMode: blenderMode)
        }
        .onChange(of: items) { updated in
            store.setKeys(updated, forProfileId: profileId, blenderMode: blenderMode)
        }
    }

    private func applyQuickMacro(label: String, ctrl: Bool, shift: Bool, alt: Bool, win: Bool, key: String) {
        newLabel = label
        modCtrl = ctrl
        modShift = shift
        modAlt = alt
        modWin = win
        if let idx = MacroKeyCatalog.keys.firstIndex(where: { $0.name.caseInsensitiveCompare(key) == .orderedSame }) {
            selectedKeyIndex = idx
        }
    }

    private func addPendingKey() {
        let vk = MacroKeyCatalog.keys.indices.contains(selectedKeyIndex)
            ? MacroKeyCatalog.keys[selectedKeyIndex].vk
            : 0x46
        let combo = MacroKeyCatalog.combo(ctrl: modCtrl, shift: modShift, alt: modAlt, win: modWin, keyVk: vk)
        let title = newLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalLabel = title.isEmpty ? ExpressKeyStore.describeCombo(combo) : title
        items.append(
            CustomExpressKey(
                id: UUID().uuidString,
                label: finalLabel,
                vks: combo,
                isHold: newIsHold,
                isModal: !newIsHold && newIsModal
            )
        )
        newLabel = ""
    }
}

private struct ExpressKeyDetailEditorView: View {
    @Binding var item: CustomExpressKey

    @State private var ctrl = false
    @State private var shift = false
    @State private var alt = false
    @State private var win = false
    @State private var selectedKeyIndex = 0
    @State private var loaded = false

    var body: some View {
        Form {
            Section("Gomb adatai") {
                TextField("Felirat", text: $item.label)
                Toggle("Tartás (Hold) mód", isOn: $item.isHold)
                    .onChange(of: item.isHold) { hold in
                        if hold { item.isModal = false }
                    }
                Toggle("Modális húzás (pl. Blender F)", isOn: $item.isModal)
                    .disabled(item.isHold)
            }

            Section("Billentyűkombináció") {
                ComboEditorControls(
                    ctrl: $ctrl,
                    shift: $shift,
                    alt: $alt,
                    win: $win,
                    selectedKeyIndex: $selectedKeyIndex
                )
            }
        }
        .navigationTitle(item.label.isEmpty ? "Gomb szerkesztése" : item.label)
        .onAppear {
            guard !loaded else { return }
            let split = MacroKeyCatalog.splitCombo(item.vks)
            ctrl = split.ctrl
            shift = split.shift
            alt = split.alt
            win = split.win
            if let idx = MacroKeyCatalog.keys.firstIndex(where: { $0.vk == split.keyVk }) {
                selectedKeyIndex = idx
            }
            loaded = true
        }
        .onChange(of: ctrl) { _ in syncCombo() }
        .onChange(of: shift) { _ in syncCombo() }
        .onChange(of: alt) { _ in syncCombo() }
        .onChange(of: win) { _ in syncCombo() }
        .onChange(of: selectedKeyIndex) { _ in syncCombo() }
    }

    private func syncCombo() {
        guard loaded, MacroKeyCatalog.keys.indices.contains(selectedKeyIndex) else { return }
        let vk = MacroKeyCatalog.keys[selectedKeyIndex].vk
        item.vks = MacroKeyCatalog.combo(ctrl: ctrl, shift: shift, alt: alt, win: win, keyVk: vk)
    }
}

// MARK: - Customizable Pie Menu Editor View (Navigated inside Settings NavigationStack)

struct PieMenuEditorView: View {
    let profileId: String
    let profileTitle: String
    let blenderMode: BlenderWorkspaceMode
    @ObservedObject var store: PieMenuStore

    @State private var slices: [CustomPieSlice] = []

    var body: some View {
        Form {
            Section("Aktív profil: \(profileTitle)") {
                ForEach($slices) { $slice in
                    NavigationLink {
                        PieSliceDetailEditorView(slice: $slice)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: slice.icon)
                                .font(.system(size: 16, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 34, height: 34)
                                .background(slice.color.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(slice.title)
                                    .font(.body.weight(.semibold))
                                Text(slice.action.shortDescription)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }

            Section {
                Button("Alapértelmezett Pie visszaállítása", role: .destructive) {
                    store.resetToDefaults(forProfileId: profileId, blenderMode: blenderMode)
                    slices = store.slices(forProfileId: profileId, blenderMode: blenderMode)
                }
            }
        }
        .navigationTitle("Pie Menü Szerkesztő")
        .onAppear {
            slices = store.slices(forProfileId: profileId, blenderMode: blenderMode)
        }
        .onChange(of: slices) { updated in
            if updated.count == 8 {
                store.setSlices(updated, forProfileId: profileId, blenderMode: blenderMode)
            }
        }
    }
}

private struct PieSliceDetailEditorView: View {
    @Binding var slice: CustomPieSlice

    private enum ActionKind: String, CaseIterable, Identifiable {
        case builtIn = "Beépített művelet"
        case keyCombo = "Billentyűkombináció"

        var id: String { rawValue }
    }

    @State private var actionKind: ActionKind = .builtIn
    @State private var builtInAction: PieBuiltInAction = .undo
    @State private var isModal = false
    @State private var ctrl = false
    @State private var shift = false
    @State private var alt = false
    @State private var win = false
    @State private var selectedKeyIndex = 5
    @State private var loaded = false

    var body: some View {
        Form {
            Section("Megjelenés") {
                TextField("Szelet felirata", text: $slice.title)

                Picker("Szín", selection: $slice.tintName) {
                    ForEach(PieTintPreset.allCases) { preset in
                        HStack {
                            Circle()
                                .fill(preset.color)
                                .frame(width: 12, height: 12)
                            Text(preset.displayName)
                        }
                        .tag(preset.rawValue)
                    }
                }

                Picker("Ikon", selection: $slice.icon) {
                    ForEach(PieIconCatalog.symbols, id: \.name) { sym in
                        Label(sym.label, systemImage: sym.name).tag(sym.name)
                    }
                }
            }

            Section("Művelet") {
                Picker("Típus", selection: $actionKind) {
                    ForEach(ActionKind.allCases) { kind in
                        Text(kind.rawValue).tag(kind)
                    }
                }
                .pickerStyle(.segmented)

                if actionKind == .builtIn {
                    Picker("Beépített művelet", selection: $builtInAction) {
                        ForEach(PieBuiltInAction.allCases) { act in
                            Text(act.displayName).tag(act)
                        }
                    }
                } else {
                    ComboEditorControls(
                        ctrl: $ctrl,
                        shift: $shift,
                        alt: $alt,
                        win: $win,
                        selectedKeyIndex: $selectedKeyIndex
                    )
                    Toggle("Modális húzás (pl. Blender F)", isOn: $isModal)
                }
            }
        }
        .navigationTitle(slice.title.isEmpty ? "Szelet szerkesztése" : slice.title)
        .onAppear {
            guard !loaded else { return }
            switch slice.action {
            case .builtIn(let act):
                actionKind = .builtIn
                builtInAction = act
            case .keyCombo(let vks):
                actionKind = .keyCombo
                isModal = false
                loadCombo(vks)
            case .modalAdjust(let vks):
                actionKind = .keyCombo
                isModal = true
                loadCombo(vks)
            }
            loaded = true
        }
        .onChange(of: actionKind) { _ in syncAction() }
        .onChange(of: builtInAction) { _ in syncAction() }
        .onChange(of: isModal) { _ in syncAction() }
        .onChange(of: ctrl) { _ in syncAction() }
        .onChange(of: shift) { _ in syncAction() }
        .onChange(of: alt) { _ in syncAction() }
        .onChange(of: win) { _ in syncAction() }
        .onChange(of: selectedKeyIndex) { _ in syncAction() }
    }

    private func loadCombo(_ vks: [Int]) {
        let split = MacroKeyCatalog.splitCombo(vks)
        ctrl = split.ctrl
        shift = split.shift
        alt = split.alt
        win = split.win
        if let idx = MacroKeyCatalog.keys.firstIndex(where: { $0.vk == split.keyVk }) {
            selectedKeyIndex = idx
        }
    }

    private func syncAction() {
        guard loaded else { return }
        if actionKind == .builtIn {
            slice.action = .builtIn(builtInAction)
        } else if MacroKeyCatalog.keys.indices.contains(selectedKeyIndex) {
            let vk = MacroKeyCatalog.keys[selectedKeyIndex].vk
            let vks = MacroKeyCatalog.combo(ctrl: ctrl, shift: shift, alt: alt, win: win, keyVk: vk)
            slice.action = isModal ? .modalAdjust(vks: vks) : .keyCombo(vks: vks)
        }
    }
}
