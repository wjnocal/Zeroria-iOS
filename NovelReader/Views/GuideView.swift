import SwiftUI

struct GuideView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.replayGuide) private var replay
    @AppStorage("guide.seen") private var seen = false
    @State private var query = ""
    private var groups: [[GuideStep]] {
        [GuideStep.basics,GuideStep.operations,GuideStep.manga,GuideStep.settings + [.columns,.ruleUpdate],GuideStep.reader,GuideStep.pictures]
    }
    var body: some View {
        NavigationStack {
            List {
                if query.isEmpty {
                    Section {
                        RiverBanner {
                            VStack(alignment:.leading,spacing:14) {
                                Text("阅读指南").readingTitle(26)
                                if replay != nil {
                                    Button("重播完整教程",systemImage:"play.fill") {
                                        play(GuideStep.full + GuideStep.reader + GuideStep.pictures)
                                    }.buttonStyle(.borderedProminent).accessibilityIdentifier("guide.replay")
                                }
                            }
                        }.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    } footer: { Text("阅读演示使用样本，不打开你的书，也不改动书签和进度。") }
                    if replay != nil {
                        Section("按需演示") {
                            Button("书架与漫画",systemImage:"rectangle.stack") { play(GuideStep.manga) }
                            Button("小说阅读",systemImage:"text.book.closed") { play(GuideStep.reader) }
                                .accessibilityIdentifier("guide.novelDemo")
                            Button("漫画阅读",systemImage:"square.grid.2x2") { play(GuideStep.pictures) }
                        }
                    }
                }
                ForEach(groups.indices,id:\.self) { index in
                    let group = groups[index].filter { query.isEmpty || ($0.copy.1 + $0.copy.2).localizedCaseInsensitiveContains(query) }
                    if !group.isEmpty {
                        Section(groups[index].first?.section ?? "") {
                            ForEach(group) { step in
                                DisclosureGroup {
                                    Text(step.copy.2).font(.subheadline).lineSpacing(4).foregroundStyle(.secondary)
                                } label: { Label(step.copy.1,systemImage:step.copy.0) }
                            }
                        }
                    }
                }
            }
            .searchable(text:$query,prompt:"搜索使用方法")
            .overlay {
                if !query.isEmpty && !groups.joined().contains(where:{ ($0.copy.1 + $0.copy.2).localizedCaseInsensitiveContains(query) }) {
                    ContentUnavailableView.search(text:query)
                }
            }
            .navigationTitle("使用帮助").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
            .onAppear { seen = true }
        }
    }
    private func play(_ steps:[GuideStep]) {
        dismiss()
        replay?(steps)
    }
}

/// This standalone canvas holds no library reference, reading timer, saved
/// position or network service. Its markers are the same as in the readers.
struct GuideReaderSample: View {
    let pictures: Bool
    var body: some View {
        ZStack {
            Color.paper.ignoresSafeArea()
            if pictures {
                if let image = UIImage(named:"River.png") {
                    Image(uiImage:image).resizable().scaledToFit().frame(maxWidth:740)
                }
            } else {
                VStack(alignment:.leading,spacing:20) {
                    Text("赤壁赋").readingTitle(26)
                    Text("壬戌之秋，七月既望，苏子与客泛舟游于赤壁之下。清风徐来，水波不兴。\n\n举酒属客，诵明月之诗，歌窈窕之章。")
                        .font(.title3).lineSpacing(10)
                }.frame(maxWidth:540).padding(32)
            }
            Color.clear.frame(width:120,height:80).guideSpot(pictures ? .artwork : .menu)
            VStack {
                HStack {
                    Image(systemName:"chevron.left")
                    Spacer()
                    Text(pictures ? "漫画阅读演示" : "小说阅读演示").font(.subheadline.bold())
                    Spacer()
                    Image(systemName:pictures ? "slider.horizontal.3" : "bookmark")
                        .frame(width:44,height:44).guideSpot(pictures ? .artOptions : .bookmark)
                }.padding(.horizontal,20)
                Spacer()
                HStack(spacing:20) {
                    if pictures {
                        Image(systemName:"chevron.left")
                        Spacer()
                        Text("1 / 3")
                        Spacer()
                        Image(systemName:"square.grid.2x2").frame(width:44,height:44).guideSpot(.thumbnails)
                    } else {
                        Text("目录").frame(minWidth:44,minHeight:44).guideSpot(.chapters)
                        Spacer()
                        Text("书签")
                        Spacer()
                        Text("批注")
                        Spacer()
                        Text("排版").frame(minWidth:44,minHeight:44).guideSpot(.typography)
                    }
                }.padding(.horizontal).crystal(RoundedRectangle(cornerRadius:20)).padding()
            }.frame(maxWidth:760)
        }.allowsHitTesting(false)
    }
}
