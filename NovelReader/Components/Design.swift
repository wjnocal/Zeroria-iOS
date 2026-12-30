import SwiftUI
import PhotosUI

extension Color {
    static let pine = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.49, green: 0.83, blue: 0.74, alpha: 1)
            : UIColor(red: 0.055, green: 0.32, blue: 0.28, alpha: 1)
    })
    static let paper = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.065, green: 0.083, blue: 0.08, alpha: 1)
            : UIColor(red: 0.977, green: 0.973, blue: 0.953, alpha: 1)
    })
    static let seal = Color(red: 0.81, green: 0.28, blue: 0.17)
}

extension View {
    @ViewBuilder func crystal<S: Shape>(_ shape: S, active: Bool = false) -> some View {
        if #available(iOS 26, *) {
            glassEffect(active ? .regular.interactive() : .regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
                .overlay(shape.stroke(.white.opacity(0.35), lineWidth: 0.6))
        }
    }

    func readingTitle(_ size: CGFloat = 30) -> some View {
        font(.system(size: size, weight: .bold, design: .serif))
    }

    @ViewBuilder func bookSource(_ id: String, _ namespace: Namespace.ID, _ reduce: Bool) -> some View {
        if #available(iOS 18, *), !reduce {
            matchedTransitionSource(id: id, in: namespace)
        } else { self }
    }

    @ViewBuilder func bookZoom(_ id: String, _ namespace: Namespace.ID, _ reduce: Bool) -> some View {
        if #available(iOS 18, *), !reduce {
            navigationTransition(.zoom(sourceID: id, in: namespace))
        } else { self }
    }
}

struct PressBook: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) var reduced
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle())
            .scaleEffect(configuration.isPressed && !reduced ? 0.965 : 1)
            .opacity(configuration.isPressed ? 0.84 : 1)
            .animation(.snappy(duration: 0.24), value: configuration.isPressed)
    }
}

struct RoundAction: View {
    let name: String
    let symbol: String
    let action: () -> Void

    init(_ name: String, _ symbol: String, action: @escaping () -> Void) {
        self.name = name
        self.symbol = symbol
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18, weight: .medium))
                .frame(width: 44, height: 44).crystal(Circle(), active: true)
        }
        .buttonStyle(.plain).accessibilityLabel(name)
    }
}

struct RiverBanner<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) var reduced
    @State private var entered = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        content().foregroundStyle(Color(red: 0.09, green: 0.19, blue: 0.16))
            .frame(maxWidth: .infinity, minHeight: 135, alignment: .leading)
            .padding(.horizontal, 20).padding(.vertical, 14)
            .background {
                GeometryReader { geo in
                    Image(uiImage: UIImage(named: "River.png") ?? UIImage()).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .trailing)
                        .clipped()
                        .scaleEffect(entered || reduced ? 1 : 1.09, anchor: .trailing)
                        .animation(.easeOut(duration: 1.3), value: entered)
                    LinearGradient(colors: [Color(red: 1, green: 0.94, blue: 0.82).opacity(0.92), .clear],
                                   startPoint: .leading, endPoint: UnitPoint(x: 0.68, y: 0.5))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 23))
            .onAppear { entered = true }
    }
}

struct BookCoverView: View {
    private let title: String
    private let author: String
    private let isPinned: Bool
    private let cover: Data?
    private let index: Int

    init(book: BookRecord) {
        title = book.title
        author = book.author
        isPinned = book.isPinned
        cover = book.coverData
        index = Classics.titles.firstIndex(of: title) ?? title.utf8.reduce(0) { ($0 + Int($1)) % 3 }
    }

    private static let panels: [UIImage] = {
        guard let image = UIImage(named: "Jackets")?.cgImage else { return [] }
        let width = image.width / 3
        return (0..<3).compactMap { i in
            image.cropping(to: CGRect(x: i * width + 4, y: 0, width: width - 8, height: image.height)).map { UIImage(cgImage: $0) }
        }
    }()

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            Group {
                if let data = cover {
                    ShelfArtwork(bytes:data, size:proxy.size) { jacket(width:w) }
                } else {
                    jacket(width:w)
                }
            }
            .frame(width: w, height: proxy.size.height).clipped()
            .overlay(alignment: .leading) {
                LinearGradient(colors: [.black.opacity(0.24), .white.opacity(0.25), .black.opacity(0.1), .clear],
                               startPoint: .leading, endPoint: .trailing).frame(width: w * 0.085)
            }
            .clipShape(RoundedRectangle(cornerRadius: w * 0.052))
            .shadow(color: .black.opacity(0.16), radius: w * 0.045, x: 1, y: w * 0.04)
            .overlay(alignment: .topTrailing) {
                if isPinned { Image(systemName: "bookmark.fill").foregroundStyle(Color.seal).padding(.trailing, 6) }
            }
        }
        .accessibilityHidden(true)
    }

    private func jacket(width w: CGFloat) -> some View {
        ZStack {
            if Self.panels.indices.contains(index) {
                Image(uiImage: Self.panels[index]).resizable()
            } else { Color.pine }
            VStack(spacing: w * 0.045) {
                Text(title).font(.system(size: w * 0.167, weight: .semibold, design: .serif))
                    .lineLimit(2).minimumScaleFactor(0.52)
                Text(author).font(.system(size: w * 0.085)).lineLimit(1)
                    .opacity(0.82)
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(index == 1 ? Color.white : Color(red: 0.15, green: 0.14, blue: 0.12))
            .padding(.horizontal, w * 0.09).padding(.top, w * 0.12)
        }
    }
}

enum Classics {
    static let titles = ["赤壁赋", "记承天寺夜游", "桃花源记"]
    static let collection: [BookRecord] = [
        ("苏轼", """
        壬戌之秋，七月既望，苏子与客泛舟游于赤壁之下。清风徐来，水波不兴。举酒属客，诵明月之诗，歌窈窕之章。少焉，月出于东山之上，徘徊于斗牛之间。白露横江，水光接天。纵一苇之所如，凌万顷之茫然。浩浩乎如冯虚御风，而不知其所止；飘飘乎如遗世独立，羽化而登仙。
        于是饮酒乐甚，扣舷而歌之。歌曰：“桂棹兮兰桨，击空明兮溯流光。渺渺兮予怀，望美人兮天一方。”客有吹洞箫者，倚歌而和之。其声呜呜然，如怨如慕，如泣如诉，余音袅袅，不绝如缕。舞幽壑之潜蛟，泣孤舟之嫠妇。
        苏子愀然，正襟危坐，而问客曰：“何为其然也？”客曰：“月明星稀，乌鹊南飞，此非曹孟德之诗乎？西望夏口，东望武昌，山川相缪，郁乎苍苍，此非孟德之困于周郎者乎？方其破荆州，下江陵，顺流而东也，舳舻千里，旌旗蔽空，酾酒临江，横槊赋诗，固一世之雄也，而今安在哉？况吾与子渔樵于江渚之上，侣鱼虾而友麋鹿，驾一叶之扁舟，举匏樽以相属。寄蜉蝣于天地，渺沧海之一粟。哀吾生之须臾，羡长江之无穷。挟飞仙以遨游，抱明月而长终。知不可乎骤得，托遗响于悲风。”
        苏子曰：“客亦知夫水与月乎？逝者如斯，而未尝往也；盈虚者如彼，而卒莫消长也。盖将自其变者而观之，则天地曾不能以一瞬；自其不变者而观之，则物与我皆无尽也，而又何羡乎！且夫天地之间，物各有主，苟非吾之所有，虽一毫而莫取。惟江上之清风，与山间之明月，耳得之而为声，目遇之而成色，取之无禁，用之不竭，是造物者之无尽藏也，而吾与子之所共适。”
        客喜而笑，洗盏更酌。肴核既尽，杯盘狼籍。相与枕藉乎舟中，不知东方之既白。
        """),
        ("苏轼", "元丰六年十月十二日夜，解衣欲睡，月色入户，欣然起行。念无与为乐者，遂至承天寺寻张怀民。怀民亦未寝，相与步于中庭。\n庭下如积水空明，水中藻、荇交横，盖竹柏影也。何夜无月？何处无竹柏？但少闲人如吾两人者耳。"),
        ("陶渊明", """
        晋太元中，武陵人捕鱼为业。缘溪行，忘路之远近。忽逢桃花林，夹岸数百步，中无杂树，芳草鲜美，落英缤纷，渔人甚异之。复前行，欲穷其林。
        林尽水源，便得一山，山有小口，仿佛若有光。便舍船，从口入。初极狭，才通人。复行数十步，豁然开朗。土地平旷，屋舍俨然，有良田、美池、桑竹之属。阡陌交通，鸡犬相闻。其中往来种作，男女衣着，悉如外人。黄发垂髫，并怡然自乐。
        见渔人，乃大惊，问所从来。具答之。便要还家，设酒杀鸡作食。村中闻有此人，咸来问讯。自云先世避秦时乱，率妻子邑人来此绝境，不复出焉，遂与外人间隔。问今是何世，乃不知有汉，无论魏晋。此人一一为具言所闻，皆叹惋。余人各复延至其家，皆出酒食。停数日，辞去。此中人语云：“不足为外人道也。”
        既出，得其船，便扶向路，处处志之。及郡下，诣太守，说如此。太守即遣人随其往，寻向所志，遂迷，不复得路。
        南阳刘子骥，高尚士也，闻之，欣然规往。未果，寻病终。后遂无问津者。
        """)
    ].enumerated().map { index, pair in
        BookRecord(title: titles[index], author: pair.0, fileType: .txt, category: "古文",
                   chapters: [Chapter(title: titles[index], content: pair.1)])
    }
}
