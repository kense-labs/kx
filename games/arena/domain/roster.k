namespace roster;

// Each row is an independent combat profile. Route digits are light, heavy,
// advancing light and low light. A special completes the sequence.
struct Skill {
    style:    i64,
    faction:  i64,
    reach:    i64,
    damage:   i64,
    cost:     i64,
    cooldown: i64,
    route:    i64,
    finish:   i64,
    power:    i64,
}

fn profile(style: i64, faction: i64, reach: i64, damage: i64, cost: i64,
           cooldown: i64, route: i64, finish: i64, power: i64) -> Skill {
    return Skill { style: style, faction: faction, reach: reach, damage: damage,
        cost: cost, cooldown: cooldown, route: route, finish: finish, power: power };
}

fn skill(id: i64) -> Skill {
    assert(id >= 0 && id < 40);
    // 魏
    if id == 0 { return profile(0, 0, 162, 18, 38, 58, 112, 3, 9); } // 曹操
    if id == 1 { return profile(1, 0, 118, 15, 32, 52, 121, 6, 7); } // 曹丕
    if id == 2 { return profile(2, 0, 127, 22, 43, 73, 321, 1, 12); } // 张辽
    if id == 3 { return profile(3, 0, 245, 15, 37, 60, 431, 5, 10); } // 张郃
    if id == 4 { return profile(0, 0, 171, 18, 43, 66, 212, 2, 14); } // 夏侯惇
    if id == 5 { return profile(5, 0, 236, 12, 35, 58, 441, 4, 20); } // 郭嘉
    if id == 6 { return profile(6, 0, 103, 26, 48, 78, 222, 0, 14); } // 许褚
    if id == 7 { return profile(7, 0, 128, 15, 39, 65, 134, 7, 11); } // 徐晃
    if id == 8 { return profile(9, 0, 154, 21, 45, 71, 423, 3, 13); } // 典韦
    if id == 9 { return profile(9, 0, 123, 19, 41, 69, 243, 2, 12); } // 曹仁
    // 蜀
    if id == 10 { return profile(1, 1, 139, 17, 37, 56, 113, 6, 11); } // 赵云
    if id == 11 { return profile(8, 1, 186, 17, 40, 63, 413, 1, 14); } // 姜维
    if id == 12 { return profile(2, 1, 144, 23, 47, 77, 122, 0, 15); } // 关羽
    if id == 13 { return profile(7, 1, 135, 16, 39, 61, 314, 4, 17); } // 魏延
    if id == 14 { return profile(1, 1, 163, 14, 42, 68, 241, 5, 16); } // 黄忠
    if id == 15 { return profile(5, 1, 228, 13, 36, 59, 414, 3, 15); } // 诸葛亮
    if id == 16 { return profile(0, 1, 153, 21, 44, 74, 221, 1, 17); } // 张飞
    if id == 17 { return profile(1, 1, 128, 19, 42, 62, 331, 0, 12); } // 马超
    if id == 18 { return profile(4, 1, 184, 16, 35, 55, 342, 7, 12); } // 马岱
    if id == 19 { return profile(9, 1, 147, 17, 40, 66, 141, 2, 18); } // 刘备
    // 吴
    if id == 20 { return profile(0, 2, 159, 20, 44, 71, 211, 3, 12); } // 孙坚
    if id == 21 { return profile(4, 2, 208, 17, 41, 70, 424, 5, 13); } // 陆逊
    if id == 22 { return profile(7, 2, 132, 17, 36, 64, 312, 6, 13); } // 甘宁
    if id == 23 { return profile(3, 2, 267, 16, 40, 65, 143, 0, 17); } // 太史慈
    if id == 24 { return profile(4, 2, 160, 18, 42, 72, 242, 4, 23); } // 黄盖
    if id == 25 { return profile(5, 2, 251, 14, 39, 68, 144, 7, 15); } // 周瑜
    if id == 26 { return profile(6, 2, 111, 24, 46, 73, 224, 2, 19); } // 周泰
    if id == 27 { return profile(1, 2, 112, 18, 35, 58, 341, 1, 13); } // 凌统
    if id == 28 { return profile(2, 2, 119, 20, 37, 66, 412, 5, 18); } // 吕蒙
    if id == 29 { return profile(8, 2, 164, 20, 43, 70, 332, 6, 16); } // 孙策
    // 群雄
    if id == 30 { return profile(1, 3, 129, 27, 53, 85, 322, 0, 19); } // 吕布
    if id == 31 { return profile(4, 3, 188, 18, 46, 67, 132, 3, 16); } // 袁绍
    if id == 32 { return profile(2, 3, 114, 24, 42, 75, 232, 2, 16); } // 高顺
    if id == 33 { return profile(7, 3, 126, 18, 40, 69, 434, 7, 16); } // 张绣
    if id == 34 { return profile(3, 3, 249, 13, 33, 54, 411, 1, 16); } // 韩遂
    if id == 35 { return profile(5, 3, 219, 15, 38, 61, 442, 4, 25); } // 陈宫
    if id == 36 { return profile(0, 3, 146, 22, 48, 76, 223, 5, 21); } // 董卓
    if id == 37 { return profile(1, 3, 146, 16, 39, 59, 333, 6, 15); } // 公孙瓒
    if id == 38 { return profile(8, 3, 179, 19, 43, 64, 421, 3, 14); } // 马腾
    return profile(9, 3, 135, 20, 45, 74, 124, 7, 17); // 袁术
}
