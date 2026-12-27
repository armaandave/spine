import PhotosUI
import SwiftUI

/// A photo picked for your profile picture, opening the crop editor.
struct PickedAvatarPhoto: Identifiable {
    let id = UUID()
    let item: PhotosPickerItem
}

/// Frames a picked photo as your profile picture: drag and pinch it under the circle, straighten it on the dial, turn it
/// a quarter at a time, and see it small beside your name as everyone else will. ✓ saves exactly what the circle holds
/// and closes; a save that fails says why and leaves your crop as it was.
struct AvatarCropEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let viewModel: ProfileSettingsViewModel
    let name: String
    let username: String
    let onSaved: (UserProfile) -> Void

    @State private var item: PhotosPickerItem
    @State private var photo: AvatarPhoto?
    @State private var live = AvatarCropLive()
    /// The dial's degrees, clockwise.
    @State private var straighten: Double = 0
    @State private var quarterTurns = 0
    @State private var isStraightening = false
    @State private var hasFailedToLoad = false
    @State private var isSaving = false
    /// Why the last save failed.
    @State private var saveError: String?
    @State private var isPickerPresented = false
    @State private var repicked: PhotosPickerItem?
    /// The room left for the circle, on screen.
    @State private var stage = CGRect.zero
    @State private var resets = 0

    private static let space = "avatar-crop"
    private static let margin: CGFloat = 20

    init(
        picked: PickedAvatarPhoto,
        viewModel: ProfileSettingsViewModel,
        name: String,
        username: String,
        onSaved: @escaping (UserProfile) -> Void
    ) {
        _item = State(initialValue: picked.item)
        self.viewModel = viewModel
        self.name = name
        self.username = username
        self.onSaved = onSaved
    }

    var body: some View {
        NavigationStack {
            ZStack {
                picture
                    .ignoresSafeArea()

                VStack(spacing: 0) {
                    preview
                        .padding(.top, 8)
                    Color.clear
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { stage = $0 }
                        .allowsHitTesting(false)
                    AvatarStraightenDial(degrees: $straighten, isDragging: $isStraightening)
                        .opacity(photo == nil ? 0 : 1)
                    actions
                        .padding(.top, 18)
                        .padding(.bottom, 12)
                }
                .disabled(isSaving)
            }
            .coordinateSpace(.named(Self.space))
            .background { SpinePageBackground() }
            .navigationTitle("Profile photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) {
                        dismiss()
                    }
                    .disabled(isSaving)
                }
                SettingsConfirmToolbar(isSaving: isSaving, canSave: photo != nil) {
                    await save()
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(.white)
        .task(id: item) { await load() }
        .photosPicker(
            isPresented: $isPickerPresented,
            selection: $repicked,
            matching: .images,
            preferredItemEncoding: .current
        )
        .onChange(of: repicked) { _, picked in
            guard let picked else { return }
            item = picked
            repicked = nil
        }
        .alert("Couldn't save", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
        .sensoryFeedback(.selection, trigger: Int(straighten.rounded())) { _, _ in isStraightening }
        .sensoryFeedback(.impact(weight: .medium), trigger: straighten == 0) { _, isLevel in isLevel && isStraightening }
        .sensoryFeedback(.impact(weight: .light), trigger: quarterTurns)
        .sensoryFeedback(.impact(weight: .light), trigger: resets)
        .sensoryFeedback(.impact(weight: .light), trigger: live.doubleTaps)
        .sensoryFeedback(.impact(weight: .light, intensity: 0.6), trigger: live.stops)
    }

    // MARK: The photo

    private var circle: CGRect {
        let side = max(0, min(stage.width - Self.margin * 2, stage.height - Self.margin * 2))
        return CGRect(x: stage.midX - side / 2, y: stage.midY - side / 2, width: side, height: side)
    }

    private var angle: Angle {
        .degrees(Double(quarterTurns) * 90 + straighten)
    }

    private var picture: some View {
        GeometryReader { proxy in
            // The canvas runs under the bars, so its own space starts above the page's.
            let origin = proxy.frame(in: .named(Self.space)).origin
            let circle = circle.offsetBy(dx: -origin.x, dy: -origin.y)

            ZStack {
                if let photo {
                    AvatarCropCanvas(photo: photo, circle: circle, angle: angle, live: live)
                        .allowsHitTesting(!isSaving)
                        // A new photo is a new canvas, starting whole and centered.
                        .id(photo.id)
                        .transition(.opacity)
                    AvatarCropShade(circle: circle, isLifted: live.isMoving || isStraightening, showsGrid: isStraightening)
                        .transition(.opacity)
                } else if hasFailedToLoad {
                    ContentUnavailableView(
                        "Couldn't open this photo",
                        systemImage: "photo",
                        description: Text("Try another one.")
                    )
                    .foregroundStyle(.white)
                    .frame(width: circle.width, height: circle.height)
                    .position(x: circle.midX, y: circle.midY)
                } else {
                    ProgressView()
                        .tint(.white)
                        .position(x: circle.midX, y: circle.midY)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Around it

    /// Your picture as others meet it: small, beside your name.
    private var preview: some View {
        HStack(spacing: 11) {
            AvatarCropPreview(photo: photo, live: live, size: 44)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                Text("@" + username)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.62))
            }
            .lineLimit(1)
        }
        .padding(.horizontal, 24)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var actions: some View {
        ZStack {
            Button {
                isPickerPresented = true
            } label: {
                Label("Choose another", systemImage: "photo.on.rectangle")
                    .font(.system(size: 15, weight: .semibold))
                    .padding(.horizontal, 18)
                    .frame(height: 44)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .accessibilityLabel("Choose another photo")

            HStack {
                Button {
                    withAnimation(turnAnimation) { quarterTurns -= 1 }
                } label: {
                    Image(systemName: "rotate.left")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Rotate left")
                .opacity(photo == nil ? 0 : 1)

                Spacer()

                Button("Reset") { reset() }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .buttonStyle(.plain)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .opacity(isChanged ? 1 : 0)
                    .disabled(!isChanged)
                    .animation(.easeOut(duration: 0.18), value: isChanged)
            }
        }
        .padding(.horizontal, Self.margin)
    }

    private var isChanged: Bool {
        photo != nil && (live.isMoved || straighten != 0 || quarterTurns % 4 != 0)
    }

    private var turnAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.86)
    }

    private func reset() {
        resets += 1
        live.fit()
        withAnimation(turnAnimation) {
            straighten = 0
            // The nearest upright turn, so it never spins the long way round.
            quarterTurns = Int((Double(quarterTurns) / 4).rounded()) * 4
        }
    }

    // MARK: Loading and saving

    private func load() async {
        hasFailedToLoad = false
        let data = try? await item.loadTransferable(type: Data.self)
        var loaded: AvatarPhoto?
        if let data { loaded = await AvatarPhoto.load(from: data) }
        guard !Task.isCancelled else { return }
        live.clear()
        straighten = 0
        quarterTurns = 0
        withAnimation(.easeOut(duration: 0.25)) {
            photo = loaded
            hasFailedToLoad = loaded == nil
        }
    }

    private func save() async {
        guard !isSaving, let photo, let crop = live.settled else { return }
        isSaving = true
        defer { isSaving = false }
        guard let picture = await crop.picture(from: photo) else { return }
        guard let updated = await viewModel.saveAvatar(picture) else {
            // Said here, where the crop still is, and not again on the page under it.
            saveError = viewModel.errorMessage
            viewModel.errorMessage = nil
            return
        }
        onSaved(updated)
        dismiss()
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )
    }
}

/// Darkens the photo outside the circle, less while you move it so you can see what's there, and draws the circle's edge.
private struct AvatarCropShade: View {
    let circle: CGRect
    let isLifted: Bool
    /// Thirds across the circle, to level a photo by.
    let showsGrid: Bool

    var body: some View {
        ZStack {
            AvatarCropHole(circle: circle)
                .fill(SpinePalette.pageBackground, style: FillStyle(eoFill: true))
                .opacity(isLifted ? 0.5 : 0.76)

            AvatarCropGrid()
                .stroke(.white.opacity(0.42), lineWidth: 0.5)
                .frame(width: circle.width, height: circle.height)
                .clipShape(Circle())
                .position(x: circle.midX, y: circle.midY)
                .opacity(showsGrid ? 1 : 0)

            Circle()
                .stroke(.white.opacity(0.92), lineWidth: 1.5)
                .frame(width: circle.width + 1.5, height: circle.height + 1.5)
                .position(x: circle.midX, y: circle.midY)
        }
        .animation(.easeOut(duration: 0.22), value: isLifted)
        .animation(.easeOut(duration: 0.22), value: showsGrid)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct AvatarCropHole: Shape {
    let circle: CGRect

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        path.addEllipse(in: circle)
        return path
    }
}

private struct AvatarCropGrid: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for third in [1.0 / 3, 2.0 / 3] {
            path.move(to: CGPoint(x: rect.minX + rect.width * third, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX + rect.width * third, y: rect.maxY))
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * third))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * third))
        }
        return path
    }
}

/// The crop drawn small, live. Its own view, so following the photo each frame redraws only this.
private struct AvatarCropPreview: View {
    let photo: AvatarPhoto?
    let live: AvatarCropLive
    let size: CGFloat

    var body: some View {
        Color.white.opacity(0.08)
            .overlay {
                if let photo, let crop = live.crop {
                    let scale = size / crop.diameter
                    Image(uiImage: photo.preview)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: photo.size.width * scale, height: photo.size.height * scale)
                        .offset(
                            x: (photo.size.width / 2 - crop.center.x) * scale,
                            y: (photo.size.height / 2 - crop.center.y) * scale
                        )
                        .rotationEffect(crop.angle)
                }
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay { Circle().strokeBorder(.white.opacity(0.24), lineWidth: 1) }
    }
}

/// The straighten dial: a ruler of degrees sliding under a fixed mark, 45 either way, holding a little at level.
struct AvatarStraightenDial: View {
    @Binding var degrees: Double
    @Binding var isDragging: Bool

    static let limit: Double = 45
    private static let spacing: CGFloat = 7
    /// Within this many degrees of level, it stays level.
    private static let hold: Double = 0.8

    /// Where the dial was as the finger came down.
    @State private var start: Double?
    /// Goes back by itself when the system takes the drag away.
    @GestureState private var isHeld = false

    var body: some View {
        VStack(spacing: 7) {
            Text("\(Int(degrees.rounded()))°")
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(degrees == 0 ? 0.5 : 0.95))

            ruler
                .frame(height: 22)
                .overlay {
                    Capsule()
                        .fill(.white)
                        .frame(width: 2, height: 22)
                }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 48)
        .contentShape(Rectangle())
        .gesture(drag)
        .onChange(of: isHeld) { _, isHeld in
            isDragging = isHeld
            if !isHeld { start = nil }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Straighten")
        .accessibilityValue("\(Int(degrees.rounded())) degrees")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: degrees = Self.settled(degrees + 1)
            case .decrement: degrees = Self.settled(degrees - 1)
            @unknown default: break
            }
        }
    }

    private var ruler: some View {
        Color.clear
            .overlay {
                HStack(spacing: 0) {
                    ForEach(-Int(Self.limit)...Int(Self.limit), id: \.self) { degree in
                        let isMajor = degree % 15 == 0
                        Capsule()
                            .fill(.white.opacity(isMajor ? 0.85 : degree % 5 == 0 ? 0.5 : 0.26))
                            .frame(width: 1, height: isMajor ? 14 : 9)
                            .frame(width: Self.spacing)
                    }
                }
                .fixedSize()
                .offset(x: -degrees * Self.spacing)
            }
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.04),
                        .init(color: .black, location: 0.32),
                        .init(color: .black, location: 0.68),
                        .init(color: .clear, location: 0.96),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 1)
            .updating($isHeld) { _, isHeld, _ in isHeld = true }
            .onChanged { value in
                let start = start ?? degrees
                self.start = start
                degrees = Self.settled(start - value.translation.width / Self.spacing)
            }
    }

    /// A turn the dial can hold: within its ends, and level when it's almost level.
    static func settled(_ degrees: Double) -> Double {
        abs(degrees) < hold ? 0 : min(max(degrees, -limit), limit)
    }
}
