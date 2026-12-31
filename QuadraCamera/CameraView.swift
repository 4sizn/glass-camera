import SwiftUI
import MetalKit
import PhotosUI
import AVKit

struct MetalPreview: UIViewRepresentable {
    let store: PreviewStore
    let aspect: CGFloat
    let onError: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(store: store, aspect: aspect, onError: onError) }
    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.framebufferOnly = false
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = 30
        view.isOpaque = true
        view.backgroundColor = .black
        view.delegate = context.coordinator
        view.autoResizeDrawable = false
        return view
    }
    func updateUIView(_ view: MTKView, context: Context) { context.coordinator.aspect = aspect }

    final class Coordinator: NSObject, MTKViewDelegate {
        let store: PreviewStore
        private var renderer: GlassRenderer?
        let onError: (String) -> Void
        var aspect: CGFloat
        private let gate = DispatchSemaphore(value: 1)
        private var reportedError = false
        private var drawnRevision: Int?
        init(store: PreviewStore, aspect: CGFloat, onError: @escaping (String) -> Void) {
            self.store = store; self.aspect = aspect; self.onError = onError
            super.init()
            // Compiling the shader takes a while on the first launch; the controls appear meanwhile.
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let result = Result {
                    guard let url = Bundle.main.url(forResource: "Quadra", withExtension: "metal") else { throw GlassError.message("렌더러 파일이 없습니다.") }
                    return try GlassRenderer(shaderURL: url)
                }
                DispatchQueue.main.async {
                    switch result {
                    case .success(let renderer): self?.renderer = renderer
                    case .failure(let error): onError(error.localizedDescription)
                    }
                }
            }
        }
        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
        func draw(in view: MTKView) {
            guard view.bounds.width > 0 else { return }
            // A camera viewport independent of display resolution; capture rerenders
            // the original still instead of enlarging this texture.
            let width = min(1080, max(1, Int(view.bounds.width*view.contentScaleFactor)))
            let size = CGSize(width: width, height: max(1, Int(CGFloat(width)/aspect)))
            if view.drawableSize != size { view.drawableSize = size; drawnRevision = nil }
            // Nothing new to show: keep the last frame and let the GPU rest.
            let revision = store.currentRevision
            guard revision != drawnRevision else { return }
            guard let renderer, let (snapshot,original) = store.pending(), gate.wait(timeout: .now()) == .success else { return }
            guard let drawable = view.currentDrawable, let command = renderer.queue.makeCommandBuffer() else { gate.signal(); return }
            do {
                try renderer.encode(image: snapshot.frame, output: drawable.texture, command: command,
                                    material: snapshot.material, tangentHalfFOV: snapshot.tangentHalfFOV, mode: original ? 1 : 0)
                command.present(drawable)
                let gate = gate, onError = onError
                command.addCompletedHandler { [weak self] buffer in
                    gate.signal()
                    if let error = buffer.error { DispatchQueue.main.async { self?.drawnRevision = nil; onError(error.localizedDescription) } }
                }
                command.commit()
                store.markSubmitted(snapshot)
                drawnRevision = revision
            } catch {
                gate.signal()
                if !reportedError { reportedError = true; onError(error.localizedDescription) }
            }
        }
    }
}

struct CameraView: View {
    @Bindable var model: CameraModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var selectedControlID = "pitch"
    @State private var showPhoto = false
    @State private var recentAd = RecentCaptureAd()
    @State private var showInfo = false
    @State private var privacyOptionsFailed = false
    @State private var pickerItem: PhotosPickerItem?
    @State private var focusPoint: CGPoint?
    @State private var shutterFlash = false

    var body: some View {
        VStack(spacing: 0) {
            topBar
            // The preview takes whatever the controls leave, so they never cover the subject.
            GeometryReader { area in
                let width = max(1, min(area.size.width-36, area.size.height*model.previewAspect))
                preview(size: CGSize(width: width, height: width/model.previewAspect))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }.padding(.vertical,6)
            footer
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .background(Color.black).foregroundStyle(.white).tint(.white)
        .preferredColorScheme(.dark)
        .task { await start() }
        .onChange(of: scenePhase) { _,phase in
            if phase == .active { model.store.redraw(); Task { await start() } }
            else if phase == .background { model.stop() }
        }
        .onChange(of: pickerItem) { _,item in
            Task {
                do { if let data = try await item?.loadTransferable(type: Data.self) { model.importImage(data) } }
                catch { model.errorMessage = error.localizedDescription }
                pickerItem = nil
            }
        }
        .onChange(of: model.shutterCount) {
            shutterFlash = true
            withAnimation(.easeOut(duration: 0.25)) { shutterFlash = false }
        }
        .alert("확인해 주세요", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("확인",role: .cancel) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .sheet(isPresented: $showPhoto) { recentPhoto }
        .sheet(isPresented: $showInfo) { info }
    }

    private func start() async {
        await model.start()
        await recentAd.start { model.isBusy }
    }

    private var isCapturingVideo: Bool { model.isRecording || model.isPreparingRecording }

    // MARK: Preview

    private func preview(size: CGSize) -> some View {
        ZStack(alignment: .bottom) {
            MetalPreview(store: model.store, aspect: model.previewAspect) { model.errorMessage = $0 }
                .frame(width: size.width, height: size.height)
                .accessibilityLabel("유리 카메라 미리보기")
                .accessibilityIdentifier("camera-preview")
                .onTapGesture(coordinateSpace: .local) { location in
                    focusPoint = location
                    model.engine.focus(at: CGPoint(x: location.x/size.width, y: location.y/size.height))
                    Task { try? await Task.sleep(for: .seconds(1)); focusPoint = nil }
                }
            Color.black.opacity(shutterFlash ? 1 : 0).allowsHitTesting(false)
            if let focusPoint {
                Rectangle().stroke(.white,lineWidth: 1.5).frame(width: 58,height: 58)
                    .shadow(color: .black.opacity(0.5),radius: 2)
                    .position(focusPoint).allowsHitTesting(false)
            }
            VStack(spacing: 0) {
                status
                Spacer(minLength: 0)
                if let message = model.cameraMessage, model.hasFrame {
                    Text(message).font(.footnote).padding(12)
                        .background(.black.opacity(0.8),in: RoundedRectangle(cornerRadius: 12)).padding(12)
                }
                if let notice = model.notice {
                    Label(notice,systemImage: "checkmark.circle.fill").font(.footnote.weight(.medium))
                        .padding(.horizontal,14).padding(.vertical,10)
                        .background(.black.opacity(0.75),in: Capsule()).padding(12)
                }
            }.allowsHitTesting(false)
            if !model.hasFrame { waiting }
        }
        .frame(width: size.width,height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }

    private var status: some View {
        HStack {
            HStack(spacing: 6) {
                Circle().fill(.white).frame(width: 6,height: 6)
                Text(verbatim: model.showOriginal ? "ORIGINAL" : "YURI")
            }
            Spacer()
            if let started=model.recordingStartedAt {
                TimelineView(.periodic(from: started,by: 1)) { context in
                    let seconds=max(0,Int(context.date.timeIntervalSince(started)))
                    HStack(spacing: 6) {
                        Circle().fill(.red).frame(width: 8,height: 8)
                        Text(verbatim: String(format: "%02d:%02d",seconds/60,seconds%60)).monospacedDigit()
                        if !model.recordingHasAudio { Image(systemName: "mic.slash.fill") }
                    }
                }.accessibilityLabel("녹화 중").accessibilityIdentifier("recording-timer")
            } else if model.isSample { Text("샘플 사진") }
            else if model.isImported { Text("불러온 사진") }
            else { Text(verbatim: "LIVE") }
        }
        .font(.footnote.weight(.bold)).tracking(0.8).lineLimit(1)
        .padding(.horizontal,14).padding(.top,12).padding(.bottom,28)
        .background(.linearGradient(colors: [.black.opacity(0.65),.clear],startPoint: .top,endPoint: .bottom))
    }

    /// No picture yet: starting up, no permission or a camera error.
    private var waiting: some View {
        ScrollView {
            VStack(spacing: 12) {
                Image(systemName: "camera.aperture").font(.system(size: 36,weight: .light)).accessibilityHidden(true)
                Text(model.cameraMessage ?? String(localized: "카메라를 준비하고 있어요")).font(.callout).multilineTextAlignment(.center)
                if model.cameraMessage != nil {
                    Group {
                        Button("설정 열기") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
                            .foregroundStyle(.black).background(.white,in: Capsule())
                        Button("카메라 다시 시작") { model.returnToCamera() }.background(Self.surface,in: Capsule())
                        Button("샘플로 살펴보기") { model.loadSample() }.background(Self.surface,in: Capsule())
                    }.buttonStyle(WideButton())
                }
            }.padding(20).frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize).defaultScrollAnchor(.center)
        .frame(maxWidth: .infinity,maxHeight: .infinity).background(Color(white: 0.09))
    }

    private struct WideButton: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.font(.callout.weight(.semibold)).padding(.horizontal,16)
                .frame(maxWidth: 260,minHeight: 44).contentShape(Capsule()).opacity(configuration.isPressed ? 0.6 : 1)
        }
    }

    // MARK: Controls

    private static let surface = Color(white: 0.13)
    private static let secondary = Color(white: 0.72)

    private var topBar: some View {
        HStack {
            Button { showInfo = true } label: { Image(systemName: "info.circle").font(.system(size: 20)).frame(width: 44,height: 44).contentShape(Rectangle()) }
                .disabled(isCapturingVideo).opacity(isCapturingVideo ? 0.35 : 1)
                .accessibilityLabel("앱 정보와 샘플 출처").accessibilityShowsLargeContentViewer { Label("앱 정보와 샘플 출처",systemImage: "info.circle") }
            Spacer()
            HStack(spacing: 0) {
                modeButton("사진",.photo,id: "mode-photo")
                modeButton("동영상",.video,id: "mode-video")
            }
            .background(Self.surface,in: Capsule().inset(by: 4))
            .disabled(isCapturingVideo || model.isSaving)
            Spacer()
            Button { model.reset() } label: { Image(systemName: "arrow.counterclockwise").font(.system(size: 19)).frame(width: 44,height: 44).contentShape(Rectangle()) }
                .accessibilityLabel("전체 초기화").accessibilityIdentifier("reset-controls")
                .accessibilityShowsLargeContentViewer { Label("전체 초기화",systemImage: "arrow.counterclockwise") }
        }.buttonStyle(.plain).padding(.horizontal,12)
    }

    private func modeButton(_ title: LocalizedStringKey, _ mode: CameraModel.CaptureMode, id: String) -> some View {
        let selected = model.captureMode == mode
        return Button { model.selectCaptureMode(mode) } label: {
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1).padding(.horizontal,16).frame(minHeight: 44)
                .foregroundStyle(selected ? (mode == .video ? .white : .black) : Self.secondary)
                .background(selected ? (mode == .video ? Self.record : .white) : .clear,in: Capsule().inset(by: 6))
                .opacity(isCapturingVideo && !selected ? 0.4 : 1)
                .contentShape(Rectangle())
        }.dynamicTypeSize(...DynamicTypeSize.xxLarge).accessibilityIdentifier(id).accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityShowsLargeContentViewer { Text(title) }
    }
    private static let record = Color(red: 0.85,green: 0.18,blue: 0.13)

    private var footer: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                ForEach(GlassPattern.allCases) { patternButton($0) }
            }.fixedSize(horizontal: false,vertical: true).padding(.horizontal,18)
            HStack(spacing: 6) {
                compareButton
                Rectangle().fill(.white.opacity(0.2)).frame(width: 1,height: 22)
                controlTabs
            }.padding(.leading,12)
            GlassRuler(control: selectedControl, range: selectedRange,
                       value: Binding(get: { Double(model.material[selectedControlID]) },
                                      set: { model.showOriginal = false; model.set(selectedControlID,value: $0) }))
                .frame(height: 46)
            captureButtons
        }.buttonStyle(.plain).padding(.bottom,4)
    }

    private func patternButton(_ pattern: GlassPattern) -> some View {
        let selected = model.material.pattern == pattern
        let stacked = typeSize >= .xxLarge
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 6))
        return Button {
            model.selectPattern(pattern)
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            layout {
                Image("pattern-\(pattern.rawValue)").resizable().scaledToFill()
                    .frame(width: 40,height: 40).clipShape(RoundedRectangle(cornerRadius: 10))
                Text(pattern.name).font(.footnote.weight(.semibold))
                    .lineLimit(!stacked && pattern.name.contains(" ") ? 2 : 1).minimumScaleFactor(0.6)
                    .multilineTextAlignment(stacked ? .center : .leading)
                    .frame(maxWidth: .infinity,alignment: stacked ? .center : .leading)
            }
            .padding(6).frame(maxWidth: .infinity,maxHeight: .infinity)
            .foregroundStyle(selected ? .black : Self.secondary)
            .background(selected ? .white : Self.surface,in: RoundedRectangle(cornerRadius: 14))
        }.accessibilityLabel(pattern.name).accessibilityIdentifier("pattern-\(pattern.rawValue)")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityShowsLargeContentViewer { Text(pattern.name) }
    }

    private var compareButton: some View {
        Button { model.showOriginal.toggle() } label: {
            VStack(spacing: 2) {
                Image(systemName: "square.on.square").font(.system(size: 15))
                Text(model.showOriginal ? "유리" : "원본").font(.footnote.weight(.semibold)).lineLimit(1)
            }.padding(.horizontal,8).frame(minWidth: 52,minHeight: 46)
                .foregroundStyle(model.showOriginal ? .black : .white)
                .background(model.showOriginal ? .white : .clear,in: RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
        }.dynamicTypeSize(...DynamicTypeSize.xxLarge).disabled(isCapturingVideo).opacity(isCapturingVideo ? 0.35 : 1)
            .accessibilityLabel(model.showOriginal ? "유리 보기" : "원본 비교").accessibilityIdentifier("compare")
            .accessibilityShowsLargeContentViewer { Label(model.showOriginal ? "유리 보기" : "원본 비교",systemImage: "square.on.square") }
    }

    private var controlTabs: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(displayedControls) { control in
                        let selected = selectedControlID == control.id
                        Button {
                            selectedControlID = control.id
                            model.showOriginal = false
                            UISelectionFeedbackGenerator().selectionChanged()
                        } label: {
                            HStack(spacing: 5) {
                                Text(control.title)
                                if selected { Text(verbatim: control.text(Double(model.material[control.id]))).monospacedDigit() }
                            }
                            .font(.subheadline.weight(selected ? .bold : .medium)).fixedSize()
                            .padding(.horizontal,9).frame(minHeight: 46)
                            .foregroundStyle(selected ? .white : Self.secondary)
                            .contentShape(Rectangle())
                        }.id(control.id).accessibilityLabel(control.title).accessibilityIdentifier("control-\(control.id)")
                            .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }.padding(.trailing,12)
            }.scrollIndicators(.hidden)
                .onChange(of: selectedControlID) { _,id in withAnimation { scroll.scrollTo(id) } }
        }
    }

    private var captureButtons: some View {
        HStack {
            Button {
                recentAd.show { showPhoto = true }
            } label: {
                Group {
                    if let thumbnail = model.lastThumbnail { Image(uiImage: thumbnail).resizable().scaledToFill() }
                    else { Image(systemName: "photo").font(.system(size: 22)).foregroundStyle(Self.secondary)
                        .frame(maxWidth: .infinity,maxHeight: .infinity).background(Self.surface) }
                }.frame(width: 52,height: 52).clipShape(RoundedRectangle(cornerRadius: 12))
            }.disabled(model.lastPhoto == nil || isCapturingVideo || model.isSaving)
                .opacity(isCapturingVideo ? 0.35 : 1)
                .accessibilityLabel("최근 촬영 보기").accessibilityIdentifier("recent-capture")
            Spacer()
            Button { model.pressShutter() } label: {
                ZStack {
                    Circle().strokeBorder(.white,lineWidth: 4).frame(width: 74,height: 74)
                    if model.isRecording { RoundedRectangle(cornerRadius: 7).fill(Self.record).frame(width: 30,height: 30) }
                    else { Circle().fill(model.captureMode == .video ? Self.record : .white).frame(width: 58,height: 58) }
                    if model.isSaving || model.isPreparingRecording { ProgressView().tint(model.captureMode == .video ? .white : .black) }
                }.contentShape(Circle()).opacity(canPressShutter || model.isSaving || model.isPreparingRecording ? 1 : 0.35)
            }.disabled(!canPressShutter)
                .accessibilityLabel(model.isRecording ? "녹화 종료" : model.captureMode == .video ? "녹화 시작" : "유리 사진 촬영")
                .accessibilityIdentifier("shutter")
            Spacer()
            Button {
                if model.isSample || model.isImported { model.returnToCamera() } else { model.engine.flip() }
            } label: {
                Image(systemName: model.isSample || model.isImported ? "camera" : "arrow.triangle.2.circlepath.camera")
                    .font(.system(size: 22)).frame(width: 52,height: 52).background(Self.surface,in: Circle())
            }.disabled(model.isSaving || isCapturingVideo).opacity(isCapturingVideo ? 0.35 : 1)
                .accessibilityLabel(model.isSample || model.isImported ? "카메라로 돌아가기" : "전후면 카메라 전환")
        }.padding(.horizontal,34)
    }

    private var canPressShutter: Bool {
        !(model.isSaving || model.isPreparingRecording || !model.hasFrame || (model.captureMode == .video && (model.isSample || model.isImported)))
    }

    private var displayedControls: [GlassControl] {
        // Presentation order is independent of the material hash and saved values.
        ["pitch","relief","roundness","thickness","edge","reflection","lightAngle"].compactMap { id in
            model.material.controls.first { $0.id == id }
        }
    }

    private var selectedControl: GlassControl {
        model.material.controls.first { $0.id == selectedControlID } ?? model.material.controls[0]
    }

    private var selectedRange: ClosedRange<Double> {
        let control=selectedControl
        var lower=control.min, upper=control.max
        // The relief must fit inside the plate. Keep the dial in valid bounds
        // so dragging to an endpoint never opens an error over the camera.
        if control.id == "thickness" {
            lower=max(lower,ceil(Double(model.material.relief+model.material.microHeight+0.5001)/control.step)*control.step)
        } else if control.id == "relief" {
            upper=min(upper,floor(Double(model.material.thickness-model.material.microHeight-0.5001)/control.step)*control.step)
        }
        return lower...upper
    }

    private var recentPhoto: some View {
        NavigationStack {
            VStack {
                if let url = model.lastPhoto {
                    if url.pathExtension == "mp4" {
                        RecentVideoPlayer(url: url).id(url)
                    } else if let image = UIImage(contentsOfFile: url.path) {
                        Image(uiImage: image).resizable().scaledToFit()
                    }
                }
            }.frame(maxWidth: .infinity,maxHeight: .infinity).background(.black)
                .navigationTitle("최근 촬영").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("닫기") { showPhoto = false } } }
        }.tint(.white).preferredColorScheme(.dark)
    }

    private var info: some View {
        NavigationStack {
            List {
                Section {
                    Text("눈앞의 장면을 사각 패턴 유리 너머로 바라보세요. 화면을 누르면 초점을 맞춥니다.")
                    PhotosPicker(selection: $pickerItem,matching: .images) { Label("내 사진으로 보기",systemImage: "photo.on.rectangle") }
                        .onChange(of: pickerItem) { _,value in if value != nil { showInfo = false } }
                    sampleButton("치와와 테스트 사진",Image(uiImage: UIImage(named: "sample-dog.jpg") ?? UIImage())) { model.loadSample() }
                    sampleButton("고양이 테스트 사진",Image("sample-cat-thumb")) { model.loadSample(named: "sample-cat") }
                }
                Section("현재 버전") {
                    Text("실물 사진의 질감을 목표로 만든 효과입니다. 조명 반사는 가상 실내 조명이며 실물과의 일치는 아직 검증하지 않았습니다.")
                    Text("사진은 기기 안에서 처리합니다.")
                }
                if recentAd.offersPrivacyOptions {
                    Section("광고") {
                        Button("광고 개인정보 옵션") {
                            Task { privacyOptionsFailed = !(await recentAd.showPrivacyOptions()) }
                        }.accessibilityIdentifier("ad-privacy-options")
                    }
                }
                Section("샘플 사진 출처") {
                    Text("치와와 사진은 사용자가 효과 비교를 위해 제공한 이미지입니다.")
                    Text("Orange Tabby Cat sitting on a couch · LauraDelga · CC BY 4.0. 크기 조정, 자르기와 유리 효과 적용. 유리 선택 버튼의 그림도 같은 사진입니다.")
                    Link(destination: URL(string: "https://commons.wikimedia.org/wiki/File:Orange_Tabby_Cat_sitting_on_a_couch.jpg")!) { Label("Wikimedia Commons 원본",systemImage: "arrow.up.right.square") }
                    Link(destination: URL(string: "https://creativecommons.org/licenses/by/4.0/")!) { Label("CC BY 4.0",systemImage: "arrow.up.right.square") }
                }
            }.navigationTitle("유리 너머의 시선").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("닫기") { showInfo = false } } }
                .alert("확인해 주세요",isPresented: $privacyOptionsFailed) {
                    Button("확인",role: .cancel) {}
                } message: { Text("광고 개인정보 옵션을 열지 못했습니다. 네트워크 연결을 확인하고 다시 시도해 주세요.") }
        }.tint(.white).preferredColorScheme(.dark)
    }

    private func sampleButton(_ title: LocalizedStringKey, _ image: Image, action: @escaping () -> Void) -> some View {
        Button { action(); showInfo = false } label: {
            HStack(spacing: 14) {
                image.resizable().scaledToFill().frame(width: 64,height: 48).clipShape(RoundedRectangle(cornerRadius: 10)).accessibilityHidden(true)
                Text(title)
            }
        }
    }
}

private struct RecentVideoPlayer: View {
    @State private var player: AVPlayer

    init(url: URL) {
        // The sheet owns the same nonoptional player that it displays and plays.
        // Parent state set alongside presentation could leave VideoPlayer nil
        // while onAppear played the newly assigned, unattached player.
        _player = State(initialValue: AVPlayer(url: url))
    }

    var body: some View {
        VideoPlayer(player: player)
            .frame(maxWidth: .infinity,maxHeight: .infinity)
            .accessibilityIdentifier("recent-video-player")
            .onAppear { player.play() }
            .onDisappear { player.pause() }
    }
}

/// A horizontal scale that slides under a fixed needle. Drag to adjust, or tap a tick to jump to it.
private struct GlassRuler: View {
    let control: GlassControl
    let range: ClosedRange<Double>
    @Binding var value: Double
    @State private var dragStart: Double?
    /// Points from one end of the range to the other.
    private let length: CGFloat = 320

    private var span: Double { range.upperBound-range.lowerBound }

    var body: some View {
        GeometryReader { geometry in
            let center = geometry.size.width/2
            Canvas { context,size in
                let fraction = span > 0 ? min(1,max(0,(value-range.lowerBound)/span)) : 0
                for index in 0...40 {
                    let x = center+(Double(index)/40-fraction)*length, major = index%5 == 0
                    context.fill(Path(CGRect(x: x-0.75,y: size.height-4-(major ? 20 : 11),width: 1.5,height: major ? 20 : 11)),
                                 with: .color(Color(white: major ? 0.8 : 0.5)))
                }
                context.fill(Path(roundedRect: CGRect(x: center-1.5,y: 6,width: 3,height: size.height-10),cornerRadius: 1.5),with: .color(.white))
            }
            .mask(LinearGradient(stops: [.init(color: .clear,location: 0.12),.init(color: .black,location: 0.2),
                                         .init(color: .black,location: 0.8),.init(color: .clear,location: 0.88)],startPoint: .leading,endPoint: .trailing))
            .overlay(alignment: .bottom) {
                HStack {
                    Text(verbatim: control.number(range.lowerBound))
                    Spacer()
                    Text(verbatim: control.number(range.upperBound))
                }.font(.footnote.weight(.medium)).monospacedDigit().foregroundStyle(Color(white: 0.72))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge).padding(.horizontal,18).padding(.bottom,4)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    if dragStart == nil || drag.translation == .zero { dragStart = value }
                    guard let dragStart, abs(drag.translation.width) > 3 else { return }
                    setValue(dragStart-drag.translation.width/length*span)
                }
                .onEnded { drag in
                    if abs(drag.translation.width) <= 3 { setValue(value+(drag.location.x-center)/length*span) }
                    dragStart = nil
                })
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(control.title)
        .accessibilityValue(control.text(value))
        .accessibilityHint("눈금을 좌우로 밀어 조절합니다. 위아래 쓸기로도 조절할 수 있습니다.")
        .accessibilityIdentifier("glass-dial")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: setValue(value+control.step)
            case .decrement: setValue(value-control.step)
            @unknown default: break
            }
        }
    }

    private func setValue(_ proposed: Double) {
        let next=min(range.upperBound,max(range.lowerBound,(proposed/control.step).rounded()*control.step))
        if abs(next-value)>control.step*0.1 { value=next }
    }
}

private extension GlassControl {
    func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...2))) }
    func text(_ value: Double) -> String { unit.isEmpty ? number(value) : unit == "°" ? number(value)+unit : "\(number(value)) \(unit)" }
}

@main struct QuadraCameraApp: App {
    @State private var model: CameraModel?
    @State private var startupError: String?
    var body: some Scene {
        WindowGroup {
            Group {
                if let model { CameraView(model: model) }
                else if let startupError { ContentUnavailableView("카메라를 시작할 수 없어요",systemImage: "camera",description: Text(startupError)) }
                else { ProgressView().task { do { model = try CameraModel() } catch { startupError = error.localizedDescription } } }
            }.preferredColorScheme(.dark)
        }
    }
}
