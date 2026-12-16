namespace spin;

let BUTTON:  i64 = 1048576;
let WIND:    i64 = 19;
let RELEASE: i64 = 20;
let COST:    i64 = 10;

fn active(mode: i64) -> bool {
    return mode == WIND || mode == RELEASE;
}

struct Style {
    path:    i64, // 0 low, 1 rising, 2 sweep, 3 leap, 4 charge
    advance: i64,
    lift:    i64, // Visual offset only, in pixels.
    radius:  i64, // Initial hit.
    damage:  i64, // Second hit.
    push:    i64, // Second hit.
}

fn style(hero: i64) -> Style {
    assert(hero >= 0 && hero < 40);

    // 魏
    if hero == 0 { return Style { 2, 9, 3, 144, 6, 28 }; } // 曹操
    if hero == 1 { return Style { 3, 23, 29, 124, 7, 15 }; } // 曹丕
    if hero == 2 { return Style { 4, 31, 8, 117, 8, 27 }; } // 张辽
    if hero == 3 { return Style { 3, 17, 36, 142, 5, 19 }; } // 张郃
    if hero == 4 { return Style { 1, 12, 22, 132, 7, 32 }; } // 夏侯惇
    if hero == 5 { return Style { 0, 16, 2, 150, 5, 12 }; } // 郭嘉
    if hero == 6 { return Style { 1, 5, 26, 110, 9, 42 }; } // 许褚
    if hero == 7 { return Style { 4, 26, 5, 126, 7, 24 }; } // 徐晃
    if hero == 8 { return Style { 2, 0, 0, 125, 9, 35 }; } // 典韦
    if hero == 9 { return Style { 0, 3, 1, 137, 7, 24 }; } // 曹仁

    // 蜀
    if hero == 10 { return Style { 1, 21, 31, 125, 7, 20 }; } // 赵云
    if hero == 11 { return Style { 3, 17, 32, 137, 6, 19 }; } // 姜维
    if hero == 12 { return Style { 2, 5, 4, 143, 8, 34 }; } // 关羽
    if hero == 13 { return Style { 0, 21, 3, 126, 7, 17 }; } // 魏延
    if hero == 14 { return Style { 4, 24, 10, 136, 6, 28 }; } // 黄忠
    if hero == 15 { return Style { 1, 0, 27, 150, 5, 15 }; } // 诸葛亮
    if hero == 16 { return Style { 0, 7, 0, 123, 9, 40 }; } // 张飞
    if hero == 17 { return Style { 4, 35, 8, 115, 8, 29 }; } // 马超
    if hero == 18 { return Style { 3, 25, 30, 131, 6, 17 }; } // 马岱
    if hero == 19 { return Style { 2, 11, 7, 136, 7, 21 }; } // 刘备

    // 吴
    if hero == 20 { return Style { 4, 26, 9, 120, 8, 30 }; } // 孙坚
    if hero == 21 { return Style { 0, 14, 1, 147, 5, 26 }; } // 陆逊
    if hero == 22 { return Style { 3, 22, 32, 119, 8, 28 }; } // 甘宁
    if hero == 23 { return Style { 1, 13, 30, 142, 5, 20 }; } // 太史慈
    if hero == 24 { return Style { 2, 7, 5, 137, 7, 36 }; } // 黄盖
    if hero == 25 { return Style { 1, 8, 24, 147, 6, 18 }; } // 周瑜
    if hero == 26 { return Style { 2, 4, 3, 118, 9, 38 }; } // 周泰
    if hero == 27 { return Style { 3, 28, 34, 118, 7, 15 }; } // 凌统
    if hero == 28 { return Style { 0, 18, 2, 132, 7, 16 }; } // 吕蒙
    if hero == 29 { return Style { 4, 32, 12, 122, 7, 34 }; } // 孙策

    // 群雄
    if hero == 30 { return Style { 3, 18, 36, 114, 9, 39 }; } // 吕布
    if hero == 31 { return Style { 2, 6, 6, 148, 6, 32 }; } // 袁绍
    if hero == 32 { return Style { 4, 23, 4, 114, 9, 29 }; } // 高顺
    if hero == 33 { return Style { 0, 22, 0, 121, 8, 18 }; } // 张绣
    if hero == 34 { return Style { 1, 14, 26, 148, 5, 17 }; } // 韩遂
    if hero == 35 { return Style { 0, 9, 2, 146, 6, 14 }; } // 陈宫
    if hero == 36 { return Style { 2, 1, 0, 128, 9, 42 }; } // 董卓
    if hero == 37 { return Style { 4, 34, 13, 129, 6, 25 }; } // 公孙瓒
    if hero == 38 { return Style { 3, 19, 28, 129, 7, 28 }; } // 马腾
    return Style { 1, 11, 23, 134, 7, 32 }; // 袁术
}
