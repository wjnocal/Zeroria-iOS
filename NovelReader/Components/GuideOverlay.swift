import SwiftUI

struct GuidePointer {
    var step: GuideStep
    var report: (GuideStep,CGRect) -> Void
}

private struct GuideFocusKey: EnvironmentKey { static let defaultValue: GuidePointer? = nil }
private struct GuideReplayKey: EnvironmentKey { static let defaultValue: (([GuideStep]) -> Void)? = nil }
extension EnvironmentValues {
    var guideFocus: GuidePointer? {
        get { self[GuideFocusKey.self] }
        set { self[GuideFocusKey.self] = newValue }
    }
    var replayGuide: (([GuideStep]) -> Void)? {
        get { self[GuideReplayKey.self] }
        set { self[GuideReplayKey.self] = newValue }
    }
}

private struct GuideMarker: ViewModifier {
    @Environment(\.guideFocus) private var focus
    var names: [GuideStep]
    func body(content:Content) -> some View {
        content.background {
            if let focus, names.contains(focus.step) {
                Color.clear.allowsHitTesting(false)
                    .onGeometryChange(for:CGRect.self,of:{ $0.frame(in:.global) }) { rect in
                        focus.report(focus.step,rect)
                    }.id(focus.step)
            }
        }
    }
}

extension View {
    func guideSpot(_ names: GuideStep...) -> some View { modifier(GuideMarker(names:names)) }
    func guided(by guide:ReadingGuide) -> some View { modifier(GuideHost(guide:guide)) }
}

struct GuidePosition: Equatable {
    let highlight: CGRect?
    let card: CGRect
    init(bounds:CGRect,frame:CGRect?) {
        let area = bounds.insetBy(dx:min(12,bounds.width/10),dy:min(10,bounds.height/10))
        let w = min(444,area.width)
        let x = area.midX - w/2
        let cutout = frame?.insetBy(dx:-5,dy:-5).intersection(bounds)
        if let cutout, cutout.width >= 12, cutout.height >= 10 {
            let below = area.maxY - cutout.maxY - 10
            let above = cutout.minY - area.minY - 10
            if max(above,below) >= 152 {
                highlight = cutout
                card = CGRect(x:x,y:below >= above ? cutout.maxY + 10 : area.minY,
                              width:w,height:max(above,below))
                return
            }
            let right = area.maxX - cutout.maxX - 10, left = cutout.minX - area.minX - 10
            if max(right,left) >= 256 {
                highlight = cutout
                let sideWidth = min(w,max(right,left))
                card = CGRect(x:right >= left ? cutout.maxX + 10 : cutout.minX - 10 - sideWidth,
                              y:area.minY,width:sideWidth,height:area.height)
                return
            }
        }
        highlight = nil
        card = CGRect(x:x,y:area.minY,width:w,height:area.height)
    }
}

private struct GuideHost: ViewModifier {
    @ObservedObject var guide: ReadingGuide
    @State private var spot: GuideStep?
    @State private var target = CGRect.zero
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    private var pointer: GuidePointer? {
        guard let step = guide.current else { return nil }
        return GuidePointer(step:step) { key,rect in
            guard guide.current == key, rect.width.isFinite, rect.height.isFinite,
                  rect.width > 0, rect.height > 0 else { return }
            if spot != key { spot = key }
            if target != rect { target = rect }
        }
    }

    func body(content:Content) -> some View {
        content
            .environment(\.guideFocus,pointer)
            .disabled(guide.current != nil)
            .allowsHitTesting(guide.current == nil)
            .accessibilityHidden(guide.current != nil)
            .overlay {
                if let step = guide.current {
                    GeometryReader { proxy in
                        let bounds = CGRect(origin:.zero,size:proxy.size)
                        let global = proxy.frame(in:.global)
                        let local = spot == step ? target.offsetBy(dx:-global.minX,dy:-global.minY) : nil
                        let position = GuidePosition(bounds:bounds,frame:local)
                        ZStack(alignment:.topLeading) {
                            Color.clear.contentShape(Rectangle()).onTapGesture {}.accessibilityHidden(true)
                            Canvas { context,size in
                                var path = Path()
                                path.addRect(CGRect(origin:.zero,size:size))
                                if let hit = position.highlight {
                                    let inset = proxy.safeAreaInsets
                                    path.addRoundedRect(in:hit.offsetBy(dx:inset.leading,dy:inset.top),cornerSize:CGSize(width:14,height:14))
                                }
                                context.fill(path,with:.color(.black.opacity(scheme == .dark ? 0.68 : 0.52)),style:FillStyle(eoFill:true))
                            }
                            .ignoresSafeArea().accessibilityHidden(true).allowsHitTesting(false)
                            if let hit = position.highlight {
                                RoundedRectangle(cornerRadius:14).stroke(.white.opacity(0.92),lineWidth:2)
                                    .frame(width:hit.width,height:hit.height).position(x:hit.midX,y:hit.midY)
                                    .accessibilityElement().accessibilityLabel("指引位置")
                                    .accessibilityIdentifier("guide.spot")
                            }
                            GuideCard(guide:guide,step:step)
                                .frame(width:position.card.width)
                                .frame(maxHeight:position.card.height)
                                .position(x:position.card.midX,y:position.card.midY)
                        }
                        .frame(width:bounds.width,height:bounds.height,alignment:.topLeading)
                        .animation(reduced ? nil : .easeInOut(duration:0.22),value:step)
                    }
                }
            }
    }
}

private struct GuideCard: View {
    @ObservedObject var guide: ReadingGuide
    let step: GuideStep
    @Environment(\.dynamicTypeSize) private var size
    @AccessibilityFocusState private var focused: Bool

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(spacing:8) {
                Label(guide.replaying ? "演示" : guide.progress.changes && guide.kind == .app ? "新增功能" : step.section,
                      systemImage:step.copy.0).lineLimit(1)
                Spacer()
                Text("\(guide.index + 1) / \(guide.queue.count)").monospacedDigit()
            }.font(.caption.bold()).foregroundStyle(Color.pine)
            ProgressView(value:Double(guide.index+1),total:Double(max(1,guide.queue.count))).tint(Color.pine)
                .accessibilityHidden(true)
            ViewThatFits(in:.vertical) {
                paragraphs.fixedSize(horizontal:false,vertical:true)
                ScrollView { paragraphs }
            }
            .id(step).transition(.opacity)
            HStack(spacing:9) {
                Button("跳过") { guide.finish(skipping:true) }.accessibilityIdentifier("guide.skip")
                Spacer(minLength:0)
                if guide.index > 0 { Button("上一步") { guide.back() }.accessibilityIdentifier("guide.back") }
                Button {
                    if guide.current == step { guide.next() }
                } label: {
                    Text(guide.end ? "完成" : "下一步")
                        .lineLimit(1).minimumScaleFactor(0.76)
                        .padding(.horizontal,18).frame(minWidth:84,minHeight:46)
                        .foregroundStyle(.white)
                        .background(Color(red:0.055,green:0.32,blue:0.28), in:Capsule())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("guide.next")
            }.font(.subheadline.weight(.semibold)).buttonBorderShape(.capsule)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge).frame(minHeight:40)
        }
        .padding(18).tint(Color.pine)
        .background(.regularMaterial,in:RoundedRectangle(cornerRadius:24,style:.continuous))
        .shadow(color:.black.opacity(0.16),radius:18,y:6)
        .accessibilityElement(children:.contain)
        .accessibilityIdentifier("guide.panel")
        .task(id:step) {
            focused = false
            await Task.yield()
            if !Task.isCancelled { focused = true }
        }
    }

    private var paragraphs: some View {
        VStack(alignment:.leading,spacing:9) {
            Text(step.copy.1).font(.title3.weight(.bold)).accessibilityFocused($focused)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("guide." + step.rawValue)
            Text(step.copy.2).font(.subheadline).lineSpacing(4).foregroundStyle(.secondary)
                .fixedSize(horizontal:false,vertical:true)
            if step == .format {
                HStack {
                    Label("TXT",systemImage:"doc.plaintext")
                    Spacer()
                    Label("EPUB",systemImage:"book.closed")
                }.font(.caption.weight(.medium)).padding(12).background(Color.pine.opacity(0.09),in:RoundedRectangle(cornerRadius:12))
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}
