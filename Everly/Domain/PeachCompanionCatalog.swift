import Foundation

struct PeachGift: Identifiable, Sendable {
    let id: Int
    let name: String
    let price: Int64
    let affection: Int
    let note: String

    static let catalog: [Self] = [
        .init(id: 1, name: "草莓软糖", price: 2, affection: 4, note: "最后一颗草莓味，留给你。"),
        .init(id: 2, name: "热可可", price: 4, affection: 4, note: "捧一会儿，手就暖了。"),
        .init(id: 3, name: "云朵棉花糖", price: 6, affection: 4, note: "今天要是有点重，就先吃点轻的。"),
        .init(id: 4, name: "小兔曲奇", price: 9, affection: 6, note: "耳朵烤歪的那只，我挑给了你。"),
        .init(id: 5, name: "橘子汽水", price: 12, affection: 6, note: "拉环给你，我等着听那一声。"),
        .init(id: 6, name: "手写明信片", price: 18, affection: 8, note: "有句话写在背面，你自己翻。"),
        .init(id: 7, name: "贝壳挂坠", price: 26, affection: 6, note: "回家以后，也能把海带在身上。"),
        .init(id: 8, name: "兔耳暖手包", price: 36, affection: 8, note: "先暖一只手，另一只给我牵。"),
        .init(id: 9, name: "白色山茶花", price: 48, affection: 8, note: "路过花店时，第一眼就看见了它。"),
        .init(id: 10, name: "彩虹拍立得", price: 66, affection: 8, note: "拍糊的那张也留着吧。"),
        .init(id: 11, name: "玻璃风铃", price: 88, affection: 10, note: "起风的时候，替我敲一下窗。"),
        .init(id: 12, name: "月亮小夜灯", price: 128, affection: 10, note: "睡前开着它，就留这一点光。"),
        .init(id: 13, name: "纸星星罐", price: 168, affection: 12, note: "有一颗没折好，拆开看看？"),
        .init(id: 14, name: "星空音乐盒", price: 268, affection: 12, note: "先听完这一小段，再告诉我像什么。"),
        .init(id: 15, name: "玫瑰留声盒", price: 520, affection: 16, note: "我录了好几遍，留的是笑场的那版。"),
    ]
}

struct PeachDate: Identifiable, Sendable {
    let id: Int
    let title: String
    let price: Int64
    let affection: Int
    let giftIDs: [Int]
    let opening: String
    let choices: [String]
    let endings: [String]

    static let catalog: [Self] = [
        .init(id: 1, title: "雨停之前", price: 1, affection: 8, giftIDs: [2, 8],
              opening: "咖啡店打烊，雨还没停。", choices: ["屋檐下聊雨", "共撑一伞回家"],
              endings: ["你们一人讲了一件喜欢下雨的理由。店里的灯熄灭时，TA 又往你这边挪了一点。", "走到家才发现，你们的外侧肩膀都湿了。TA 先伸手替你拍掉水珠。"]),
        .init(id: 2, title: "草莓只剩一颗", price: 1, affection: 8, giftIDs: [1, 4],
              opening: "便利店只剩一份草莓甜品。", choices: ["分食并把果尖留给你", "让 TA 吃并收到回礼"],
              endings: ["TA 用小勺把带果尖的那半划给你。你们在窗边慢慢吃完。", "TA 接过草莓，又跑回货架。回来时手里拿着你最喜欢的口味。"]),
        .init(id: 3, title: "拍糊的那一张", price: 1, affection: 12, giftIDs: [3, 10],
              opening: "游乐园快关门了，相机里只剩一张相纸。", choices: ["正经合照", "趁 TA 笑场拍照"],
              endings: ["相纸显影时，两个人都规规矩矩地笑着。TA 在背后写下今天的日期。", "快门正好按在 TA 笑弯腰的那一刻。照片糊了，TA 却把它塞进手机壳。"]),
        .init(id: 4, title: "末班电车的倒数第二站", price: 2, affection: 12, giftIDs: [5],
              opening: "末班电车进站了，离家还有一站。", choices: ["提前下车步行回家", "坐到终点叫醒靠肩睡着的你"],
              endings: ["你们提前下车，沿街一人喝一口汽水。过了路口，TA 还握着你的手。", "车开到终点，TA 轻轻摇醒靠在肩上的你。你睁眼时，站台只剩一盏灯亮着。"]),
        .init(id: 5, title: "把海装进口袋", price: 2, affection: 16, giftIDs: [7, 11],
              opening: "退潮时，你们捡到一枚缺了角的贝壳。", choices: ["贝壳做挂坠", "把贝壳归还海边并写下留言"],
              endings: ["TA 找来细绳，把那枚贝壳做成挂坠。回程时，它在你掌心轻轻晃动。", "你们把贝壳放回海边，各写下一句话，坐着等下一道浪把字擦掉。"]),
        .init(id: 6, title: "寄给下次见面的你", price: 3, affection: 16, giftIDs: [6],
              opening: "邮筒旁，你们各写好了一张明信片。", choices: ["当场交换明信片", "寄出并约下次见面"],
              endings: ["你把卡片念给 TA 听。TA 翻到背面，补了一句只有你们听得懂的话。", "你听着卡片落进邮筒。信到的那一天，TA 发来了下次约会的地址。"]),
        .init(id: 7, title: "花店打烊以后", price: 3, affection: 20, giftIDs: [9],
              opening: "花店打烊，店主让你们挑一枝没卖完的花。", choices: ["带山茶回家", "帮邻居送花并发现留给自己的花"],
              endings: ["TA 从厨房翻出一个空汽水瓶。白色山茶插进去，刚好露在窗帘边。", "你们把花束送给晚归的邻居。回过头，才发现 TA 在门把手上偷偷留了一枝给你。"]),
        .init(id: 8, title: "停电后的十分钟", price: 4, affection: 24, giftIDs: [12, 13],
              opening: "房间突然暗下来，远处还有一点车灯。", choices: ["点亮小夜灯看手影", "等来电时收到纸星星"],
              endings: ["小夜灯照亮墙面，TA 用手指演了一只耳朵歪掉的兔子。来电时你还在笑。", "你们静静坐在黑暗里。TA 摸索着往你手里放了一罐纸星星，你听见细细的一声响。"]),
        .init(id: 9, title: "屋顶的最后一首歌", price: 5, affection: 28, giftIDs: [14],
              opening: "屋顶快要关门，只来得及放最后一首歌。", choices: ["一起跳舞", "并肩听歌并约下次再听"],
              endings: ["你们同时踩错一步。音乐还在响，TA 拉着你笑着从头再来。", "两个人并肩听完。走下楼梯前，TA 记下歌名，说下次从这一首开始。"]),
        .init(id: 10, title: "留给明天的晚安", price: 7, affection: 32, giftIDs: [15],
              opening: "约会结束前，你们各有一次录音机会。", choices: ["录下认真约定", "留存笑场录音作起床铃"],
              endings: ["TA 认真说完晚安，补了一句明早见面的时间。你把录音存好，等到睡前再听。", "你们抢着说晚安，一起笑场。TA 把这段录音留了下来，说想拿它当起床铃。"]),
    ]
}
