import Foundation

/// UI 骨架的唯一示例数据源。接入正式功能时整体替换，不要让 View 直接构造数据。
enum PreviewContent {
    static let currentUser = PersonSummary(
        id: "current-user",
        name: "江晚",
        shortName: "晚",
        status: "今晚想安静聊一会儿",
        relationship: "久伴用户",
        note: "顺其自然，也认真回应每一次相遇。",
        avatarStyle: .graphite,
        isOnline: true
    )

    static let people: [PersonSummary] = [
        PersonSummary(
            id: "shen-zhiyao",
            name: "沈知遥",
            shortName: "遥",
            status: "刚结束今天的排练",
            relationship: "亲密朋友",
            note: "音乐制作人。表达克制，但总能记住你随口提过的小事。",
            avatarStyle: .rose,
            isOnline: true
        ),
        PersonSummary(
            id: "gu-yenchuan",
            name: "顾砚川",
            shortName: "川",
            status: "在书店整理新到的书",
            relationship: "朋友",
            note: "独立书店主理人。冷静可靠，喜欢长谈和雨天。",
            avatarStyle: .blue,
            isOnline: false
        ),
        PersonSummary(
            id: "tang-li",
            name: "唐梨",
            shortName: "梨",
            status: "正在挑今晚的电影",
            relationship: "挚友",
            note: "纪录片剪辑师。直率、敏锐，也很会接住突如其来的情绪。",
            avatarStyle: .amber,
            isOnline: true
        ),
        PersonSummary(
            id: "zhou-yuan",
            name: "周原",
            shortName: "原",
            status: "今天在城南出外勤",
            relationship: "普通朋友",
            note: "建筑摄影师。习惯用镜头记录城市里被忽略的角落。",
            avatarStyle: .mint,
            isOnline: false
        )
    ]

    static let conversations: [ConversationSummary] = [
        ConversationSummary(
            id: "conversation-shen",
            title: "沈知遥",
            preview: "那首歌我改完了，等你有空的时候听。",
            time: "刚刚",
            activityDate: .now,
            unreadCount: 2,
            kind: .direct,
            participantIDs: ["shen-zhiyao"],
            avatarStyle: .rose,
            isPinned: true,
            isMuted: false,
            generatesVoiceReplies: true
        ),
        ConversationSummary(
            id: "conversation-group",
            title: "周末电影局",
            preview: "唐梨：我把候选片单发群里了。",
            time: "18:42",
            activityDate: .now,
            unreadCount: 5,
            kind: .group,
            participantIDs: ["shen-zhiyao", "tang-li", "gu-yenchuan"],
            avatarStyle: .violet,
            isPinned: true,
            isMuted: false,
            generatesVoiceReplies: false
        ),
        ConversationSummary(
            id: "conversation-gu",
            title: "顾砚川",
            preview: "下雨了，回去路上慢一点。",
            time: "昨天",
            activityDate: .now,
            unreadCount: 0,
            kind: .direct,
            participantIDs: ["gu-yenchuan"],
            avatarStyle: .blue,
            isPinned: false,
            isMuted: false,
            generatesVoiceReplies: false
        ),
        ConversationSummary(
            id: "conversation-tang",
            title: "唐梨",
            preview: "照片收到了，这张光线很好。",
            time: "周六",
            activityDate: .now,
            unreadCount: 0,
            kind: .direct,
            participantIDs: ["tang-li"],
            avatarStyle: .amber,
            isPinned: false,
            isMuted: true,
            generatesVoiceReplies: false
        )
    ]

    static let chatMessages: [String: [ChatMessage]] = [
        "conversation-shen": [
            ChatMessage(id: "m-shen-1", senderID: "shen-zhiyao", senderName: "沈知遥", text: "今天忙完了吗？", time: "20:14", isCurrentUser: false, deliveryState: .read),
            ChatMessage(id: "m-shen-2", senderID: "current-user", senderName: "江晚", text: "刚刚结束，准备回家。你今天排练怎么样？", time: "20:16", isCurrentUser: true, deliveryState: .read),
            ChatMessage(id: "m-shen-3", senderID: "shen-zhiyao", senderName: "沈知遥", text: "比预想顺利。中间有一段总觉得太满，删掉以后反而呼吸顺了。", time: "20:17", isCurrentUser: false, deliveryState: .read),
            ChatMessage(id: "m-shen-4", senderID: "shen-zhiyao", senderName: "沈知遥", text: "那首歌我改完了，等你有空的时候听。", time: "20:18", isCurrentUser: false, deliveryState: .read)
        ],
        "conversation-group": [
            ChatMessage(id: "m-group-1", senderID: "tang-li", senderName: "唐梨", text: "周六晚上大家都可以吗？", time: "18:31", isCurrentUser: false, deliveryState: .read),
            ChatMessage(id: "m-group-2", senderID: "gu-yenchuan", senderName: "顾砚川", text: "我八点以后可以。", time: "18:35", isCurrentUser: false, deliveryState: .read),
            ChatMessage(id: "m-group-3", senderID: "current-user", senderName: "江晚", text: "我也没问题，你们先选片。", time: "18:38", isCurrentUser: true, deliveryState: .read),
            ChatMessage(id: "m-group-4", senderID: "tang-li", senderName: "唐梨", text: "我把候选片单发群里了。", time: "18:42", isCurrentUser: false, deliveryState: .read)
        ],
        "conversation-gu": [
            ChatMessage(id: "m-gu-1", senderID: "gu-yenchuan", senderName: "顾砚川", text: "你上次问的那本书到店了。", time: "昨天 16:20", isCurrentUser: false, deliveryState: .read),
            ChatMessage(id: "m-gu-2", senderID: "current-user", senderName: "江晚", text: "好，周末我过去。", time: "昨天 16:26", isCurrentUser: true, deliveryState: .read),
            ChatMessage(id: "m-gu-3", senderID: "gu-yenchuan", senderName: "顾砚川", text: "下雨了，回去路上慢一点。", time: "昨天 19:04", isCurrentUser: false, deliveryState: .read)
        ],
        "conversation-tang": [
            ChatMessage(id: "m-tang-1", senderID: "current-user", senderName: "江晚", text: "今天路过江边，拍了一张晚霞。", time: "周六 18:22", isCurrentUser: true, deliveryState: .read),
            ChatMessage(id: "m-tang-2", senderID: "tang-li", senderName: "唐梨", text: "照片收到了，这张光线很好。", time: "周六 18:24", isCurrentUser: false, deliveryState: .read)
        ]
    ]

    static let moments: [MomentSummary] = [
        MomentSummary(
            id: "moment-1",
            author: people[0],
            text: "把最后一个和弦留白之后，整首歌终于有了落点。今晚的工作到这里。",
            time: "12 分钟前",
            location: "排练室",
            mood: "平静",
            visibility: .everyone,
            imageAttachmentIDs: [],
            likeCount: 8,
            commentCount: 3,
            likedByCurrentUser: true,
            bookmarkedByCurrentUser: false,
            comments: [],
            isCurrentUserAuthor: false
        ),
        MomentSummary(
            id: "moment-2",
            author: people[2],
            text: "剪完一段很喜欢的镜头。城市醒来之前的五分钟，安静得像另一座城市。",
            time: "1 小时前",
            location: nil,
            mood: nil,
            visibility: .everyone,
            imageAttachmentIDs: [],
            likeCount: 12,
            commentCount: 4,
            likedByCurrentUser: false,
            bookmarkedByCurrentUser: false,
            comments: [],
            isCurrentUserAuthor: false
        ),
        MomentSummary(
            id: "moment-3",
            author: people[1],
            text: "雨天适合把门口那盏灯提早打开。新到的书已经上架，今晚营业到九点。",
            time: "昨天 18:05",
            location: "砚川书店",
            mood: nil,
            visibility: .everyone,
            imageAttachmentIDs: [],
            likeCount: 17,
            commentCount: 6,
            likedByCurrentUser: false,
            bookmarkedByCurrentUser: false,
            comments: [],
            isCurrentUserAuthor: false
        )
    ]

    static let memories: [MemorySummary] = [
        MemorySummary(id: "memory-1", title: "一起听完的专辑", detail: "你们在雨夜从第一首听到最后一首。", date: "8 月 24 日", icon: "headphones"),
        MemorySummary(id: "memory-2", title: "深夜长谈", detail: "聊到各自最舍不得放下的一件事。", date: "8 月 19 日", icon: "moon.stars.fill"),
        MemorySummary(id: "memory-3", title: "第一次交换歌单", detail: "她认真听完了你分享的每首歌。", date: "8 月 11 日", icon: "music.note.list")
    ]
}
