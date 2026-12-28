import SwiftUI
import UIKit

// MARK: - Floating Blender Numpad & Unicode Keyboard

struct FloatingNumpadView: View {
    let onKeyCombo: ([Int]) -> Void
    let onSendUnicodeText: (String) -> Void
    let onClose: () -> Void

    private enum PadMode: String, CaseIterable {
        case numpad = "Numpad"
        case qwerty = "QWERTY"
    }

    @State private var padMode: PadMode = .numpad
    @State private var textBuffer: String = ""
    @State private var positionOffset: CGSize = .zero
    @GestureState private var dragDelta: CGSize = .zero
    @State private var shiftOn = false
    @State private var ctrlOn = false
    @State private var altOn = false

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Image(systemName: "line.3.horizontal")
                    .font(.caption.weight(.bold))
                    .foregroundColor(.secondary)
                Text(padMode == .numpad ? "Numpad & Billentyűzet" : "QWERTY billentyűzet")
                    .font(.caption.weight(.bold))
                Spacer()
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

            if padMode == .numpad {
                numpadBody
            } else {
                qwertyBody
            }
        }
        .padding(12)
        .frame(width: padMode == .qwerty ? 520 : 276)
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
                numKey("N5", vks: [0x65], tint: .cyan)
                numKey("N0", vks: [0x60], tint: .cyan)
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
        let vk = MacroKeyCatalog.vk(forCharacter: literal) ?? 0
        if ctrlOn || altOn {
            if vk != 0 {
                onKeyCombo(combo(for: vk))
            }
        } else if shiftOn {
            onSendUnicodeText(literal.uppercased())
        } else if literal == " " {
            onKeyCombo([0x20])
        } else {
            onSendUnicodeText(literal.lowercased() == literal.uppercased() ? literal : literal.lowercased())
        }
        if !ctrlOn && !altOn {
            // Shift stays latched until tapped again, matching a floating tablet keyboard.
        } else {
            ctrlOn = false
            altOn = false
            shiftOn = false
        }
    }

    private func combo(for vk: Int) -> [Int] {
        MacroKeyCatalog.combo(ctrl: ctrlOn, shift: shiftOn, alt: altOn, win: false, keyVk: vk)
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

// MARK: - 8-Slice Radial Pie Menu

enum PieMenuItem: Int, CaseIterable, Identifiable {
    case undo = 0
    case redo = 1
    case brushSize = 2
    case brushStrength = 3
    case grab = 4
    case smooth = 5
    case numpad = 6
    case zen = 7

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .undo: return "Undo"
        case .redo: return "Redo"
        case .brushSize: return "Méret"
        case .brushStrength: return "Erő"
        case .grab: return "Grab"
        case .smooth: return "Smooth"
        case .numpad: return "Numpad"
        case .zen: return "Zen"
        }
    }

    var icon: String {
        switch self {
        case .undo: return "arrow.uturn.backward"
        case .redo: return "arrow.uturn.forward"
        case .brushSize: return "circle.dashed"
        case .brushStrength: return "dial.medium"
        case .grab: return "hand.draw"
        case .smooth: return "wand.and.stars"
        case .numpad: return "number.square"
        case .zen: return "eye.slash"
        }
    }

    var tint: Color {
        switch self {
        case .undo, .redo: return .cyan
        case .brushSize, .brushStrength: return .orange
        case .grab, .smooth: return .green
        case .numpad: return .purple
        case .zen: return .pink
        }
    }
}

struct RadialPieMenuView: View {
    let center: CGPoint
    let containerSize: CGSize
    let onSelect: (PieMenuItem) -> Void
    let onDismiss: () -> Void

    private let outerRadius: CGFloat = 128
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

                ForEach(PieMenuItem.allCases) { item in
                    let angle = (Double(item.rawValue) / 8.0) * 2.0 * .pi - (.pi / 2.0)
                    let r = (outerRadius + innerRadius) * 0.52
                    let dx = cos(angle) * r
                    let dy = sin(angle) * r

                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        onSelect(item)
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: item.icon)
                                .font(.system(size: 15, weight: .bold))
                            Text(item.title)
                                .font(.system(size: 10, weight: .bold))
                        }
                        .foregroundColor(.white)
                        .frame(width: 62, height: 48)
                        .background(item.tint.opacity(0.28), in: RoundedRectangle(cornerRadius: 12))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(item.tint.opacity(0.7), lineWidth: 1.1)
                        )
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
}

// MARK: - Interactive Region Crop ("Csak vászon") Overlay

struct RegionCropOverlayView: View {
    let initialCrop: CropRect
    let onApply: (CropRect) -> Void
    let onResetFull: () -> Void
    let onCancel: () -> Void

    @State private var crop: CropRect
    @State private var moveOrigin: CropRect? = nil

    init(
        initialCrop: CropRect,
        onApply: @escaping (CropRect) -> Void,
        onResetFull: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.initialCrop = initialCrop
        self.onApply = onApply
        self.onResetFull = onResetFull
        self.onCancel = onCancel
        _crop = State(initialValue: initialCrop.isFull ? CropRect(x: 0.15, y: 0.10, w: 0.70, h: 0.80) : initialCrop)
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = max(1, geo.size.height)
            let rect = CGRect(
                x: crop.x * w,
                y: crop.y * h,
                width: crop.w * w,
                height: crop.h * h
            )

            ZStack {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()

                // Selection box
                Rectangle()
                    .fill(Color.cyan.opacity(0.14))
                    .frame(width: rect.width, height: rect.height)
                    .overlay(Rectangle().stroke(Color.cyan, lineWidth: 2.5))
                    .position(x: rect.midX, y: rect.midY)
                    .gesture(
                        DragGesture()
                            .onChanged { val in
                                if moveOrigin == nil { moveOrigin = crop }
                                let origin = moveOrigin ?? crop
                                let dx = val.translation.width / w
                                let dy = val.translation.height / h
                                var next = origin
                                next.x = max(0, min(1.0 - origin.w, origin.x + dx))
                                next.y = max(0, min(1.0 - origin.h, origin.y + dy))
                                crop = next.clamped()
                            }
                            .onEnded { _ in
                                moveOrigin = nil
                            }
                    )

                // Top-left handle
                cropHandle(at: CGPoint(x: rect.minX, y: rect.minY)) { pt in
                    let nx = max(0, min(crop.x + crop.w - 0.15, pt.x / w))
                    let ny = max(0, min(crop.y + crop.h - 0.15, pt.y / h))
                    let right = crop.x + crop.w
                    let bottom = crop.y + crop.h
                    crop = CropRect(x: nx, y: ny, w: right - nx, h: bottom - ny).clamped()
                }

                // Bottom-right handle
                cropHandle(at: CGPoint(x: rect.maxX, y: rect.maxY)) { pt in
                    let right = max(crop.x + 0.15, min(1.0, pt.x / w))
                    let bottom = max(crop.y + 0.15, min(1.0, pt.y / h))
                    crop = CropRect(x: crop.x, y: crop.y, w: right - crop.x, h: bottom - crop.y).clamped()
                }

                // Controls bar
                VStack {
                    Spacer()
                    HStack(spacing: 12) {
                        Text(String(format: "Kivágás: %.0f%% × %.0f%%", crop.w * 100, crop.h * 100))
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
                            onApply(crop.clamped())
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
            // The settings sheet dismisses with a pan on a container above the Form.
            // Leaving that pan enabled lets a downward stroke pull the whole window away.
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

            // Interactive curve canvas
            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let h = max(1, geo.size.height)

                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.black.opacity(0.35))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.15), lineWidth: 1))

                    // Grid lines
                    Path { p in
                        for step in [0.25, 0.5, 0.75] {
                            p.move(to: CGPoint(x: w * step, y: 0))
                            p.addLine(to: CGPoint(x: w * step, y: h))
                            p.move(to: CGPoint(x: 0, y: h * step))
                            p.addLine(to: CGPoint(x: w, y: h * step))
                        }
                    }
                    .stroke(Color.white.opacity(0.1), lineWidth: 0.75)

                    // Diagonal linear reference
                    Path { p in
                        p.move(to: CGPoint(x: 0, y: h))
                        p.addLine(to: CGPoint(x: w, y: 0))
                    }
                    .stroke(Color.white.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

                    // Sampled curve path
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

                    // 3 draggable control points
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

            // Live Apple Pencil test pad
            VStack(alignment: .leading, spacing: 4) {
                Text("Élő nyomás-tesztmező (rajzolj ide Apple Pencillel):")
                    .font(.caption)
                    .foregroundColor(.secondary)

                PressureTestPadRepresentable(
                    curve: curve,
                    onSample: { raw, mapped in
                        liveRawPressure = raw
                        liveMappedPressure = mapped
                    },
                    onStrokeActive: { active in
                        pressurePadActive = active
                    }
                )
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
    let onSample: (CGFloat, CGFloat) -> Void
    let onStrokeActive: (Bool) -> Void

    func makeUIView(context: Context) -> PressureTestPadUIView {
        let v = PressureTestPadUIView()
        v.curve = curve
        v.onSample = onSample
        v.onStrokeActive = onStrokeActive
        return v
    }

    func updateUIView(_ uiView: PressureTestPadUIView, context: Context) {
        uiView.curve = curve
        uiView.onSample = onSample
        uiView.onStrokeActive = onStrokeActive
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

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            endStrokeLock()
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        // Lock before the sheet's dismiss pan can recognize the downward stroke.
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
        let raw: CGFloat = touch.maximumPossibleForce > 0
            ? min(1.0, max(0.001, touch.force / touch.maximumPossibleForce))
            : 0.5
        let mapped = curve.evaluate(raw)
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

// MARK: - ExpressKey Editor Sheet

struct ExpressKeyEditorSheet: View {
    let profileId: String
    let profileTitle: String
    let blenderMode: BlenderWorkspaceMode
    @ObservedObject var store: ExpressKeyStore
    let onClose: () -> Void

    @State private var items: [CustomExpressKey] = []
    @State private var newLabel: String = ""
    @State private var newIsHold: Bool = false
    @State private var newIsModal: Bool = false
    @State private var modCtrl = false
    @State private var modShift = false
    @State private var modAlt = false
    @State private var modWin = false
    @State private var selectedKeyIndex = 0
    @State private var customKeyText = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Aktív profil: \(profileTitle)") {
                    ForEach($items) { $item in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                TextField("Felirat", text: $item.label)
                                    .textFieldStyle(.roundedBorder)
                                Spacer()
                                Toggle("Tartás", isOn: $item.isHold)
                                    .labelsHidden()
                                Text(item.isHold ? "Hold" : (item.isModal ? "Modal" : "Tap"))
                                    .font(.caption.monospaced())
                                    .foregroundColor(.secondary)
                            }
                            Text(ExpressKeyStore.describeCombo(item.vks))
                                .font(.caption2.monospaced())
                                .foregroundColor(.secondary)
                        }
                    }
                    .onDelete { offsets in
                        items.remove(atOffsets: offsets)
                        save()
                    }
                }

                Section("Új gomb hozzáadása") {
                    TextField("Gomb felirata (pl. Mentés)", text: $newLabel)

                    Toggle("Ctrl", isOn: $modCtrl)
                    Toggle("Shift", isOn: $modShift)
                    Toggle("Alt", isOn: $modAlt)
                    Toggle("Win", isOn: $modWin)

                    Picker("Billentyű", selection: $selectedKeyIndex) {
                        ForEach(MacroKeyCatalog.keys.indices, id: \.self) { idx in
                            Text(MacroKeyCatalog.keys[idx].name).tag(idx)
                        }
                    }

                    TextField("Vagy írj be egy billentyűt (pl. Q, B, F5)", text: $customKeyText)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled(true)

                    Text("Kombináció: \(ExpressKeyStore.describeCombo(pendingCombo))")
                        .font(.caption.monospaced())
                        .foregroundColor(.cyan)

                    HStack {
                        Button("Alt+Q") { applyQuickMacro(label: "Alt+Q", ctrl: false, shift: false, alt: true, win: false, key: "Q") }
                        Button("Ctrl+B") { applyQuickMacro(label: "Ctrl+B", ctrl: true, shift: false, alt: false, win: false, key: "B") }
                        Button("Ctrl+Z") { applyQuickMacro(label: "Undo", ctrl: true, shift: false, alt: false, win: false, key: "Z") }
                    }
                    .buttonStyle(.bordered)

                    Toggle("Tartás (Hold) mód", isOn: $newIsHold)
                    Toggle("Modális húzás (pl. Blender F)", isOn: $newIsModal)
                        .disabled(newIsHold)

                    Button("Hozzáadás") {
                        addPendingKey()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(pendingCombo.isEmpty)
                }

                Section {
                    Button(AppProfile(rawValue: profileId) == nil ? "Egyedi profil gombjainak törlése" : "Alapértelmezett gombok visszaállítása", role: .destructive) {
                        store.resetToDefaults(forProfileId: profileId, blenderMode: blenderMode)
                        items = store.keys(forProfileId: profileId, blenderMode: blenderMode)
                    }
                }
            }
            .navigationTitle("ExpressKeys Szerkesztő")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Kész") {
                        save()
                        onClose()
                    }
                }
            }
            .onAppear {
                items = store.keys(forProfileId: profileId, blenderMode: blenderMode)
            }
        }
    }

    private var pendingCombo: [Int] {
        let typed = customKeyText.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyVk: Int
        if !typed.isEmpty, let vk = MacroKeyCatalog.vk(forCharacter: typed) {
            keyVk = vk
        } else if MacroKeyCatalog.keys.indices.contains(selectedKeyIndex) {
            keyVk = MacroKeyCatalog.keys[selectedKeyIndex].vk
        } else {
            return []
        }
        return MacroKeyCatalog.combo(ctrl: modCtrl, shift: modShift, alt: modAlt, win: modWin, keyVk: keyVk)
    }

    private func applyQuickMacro(label: String, ctrl: Bool, shift: Bool, alt: Bool, win: Bool, key: String) {
        newLabel = label
        modCtrl = ctrl
        modShift = shift
        modAlt = alt
        modWin = win
        customKeyText = key
        if let idx = MacroKeyCatalog.keys.firstIndex(where: { $0.name.caseInsensitiveCompare(key) == .orderedSame }) {
            selectedKeyIndex = idx
        }
    }

    private func addPendingKey() {
        let combo = pendingCombo
        guard !combo.isEmpty else { return }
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
        customKeyText = ""
        save()
    }

    private func save() {
        store.setKeys(items, forProfileId: profileId, blenderMode: blenderMode)
    }
}
