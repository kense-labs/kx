namespace appearance;

// Sprite and trail dimensions in the 960 x 720 playfield. They affect
// rendering only. The simulation decides range, damage and collisions.
let ARC:    i64 = 0;
let LONG:   i64 = 1;
let WIND:   i64 = 2;
let IMPACT: i64 = 3;
let HEAVY:  i64 = 4;

struct Look {
    dress:  const u8[:],
    height: i64,
    trail:  i64,
    radius: i64,
}

let looks: Look[40] = [
    // 魏
    Look { "皂帢绛氅", 169, ARC, 119 }, Look { "朱衣金缘", 173, ARC, 121 },
    Look { "银盔蓝披", 178, LONG, 139 }, Look { "青巾束臂", 172, ARC, 112 },
    Look { "紫氅铁甲", 179, HEAVY, 127 }, Look { "蓝巾广袖", 166, WIND, 125 },
    Look { "黄衣赤绦", 190, IMPACT, 89 }, Look { "银甲素披", 178, HEAVY, 117 },
    Look { "赭甲束腕", 191, HEAVY, 115 }, Look { "金甲朱氅", 177, ARC, 115 },
    // 蜀
    Look { "赤带蓝袍", 176, LONG, 149 }, Look { "青巾绿衫", 172, ARC, 120 },
    Look { "绿袍长髯", 187, LONG, 155 }, Look { "赤帻鳞甲", 176, ARC, 123 },
    Look { "金盔白髯", 173, ARC, 127 }, Look { "纶巾素袍", 181, WIND, 134 },
    Look { "蓝巾红带", 187, LONG, 148 }, Look { "狮盔白袍银铠", 177, LONG, 148 },
    Look { "绛巾紫衫", 171, ARC, 110 }, Look { "紫袍金冠", 174, ARC, 118 },
    // 吴
    Look { "赤帻绛衣", 178, ARC, 123 }, Look { "玄巾白袍", 169, ARC, 116 },
    Look { "锦带佩铃", 175, ARC, 113 }, Look { "朱缨美髯", 184, ARC, 132 },
    Look { "赤巾重甲", 179, HEAVY, 124 }, Look { "绯氅金甲", 183, ARC, 131 },
    Look { "束腕旧创", 186, IMPACT, 95 }, Look { "赤巾黄袴", 170, ARC, 110 },
    Look { "白衣金缘", 174, ARC, 120 }, Look { "朱甲黄氅", 178, LONG, 139 },
    // 群雄
    Look { "紫金冠百花袍", 188, LONG, 153 }, Look { "高冠紫袍", 179, ARC, 125 },
    Look { "玄甲覆面", 177, ARC, 117 }, Look { "红带短衣", 172, LONG, 136 },
    Look { "皮帽褐裘", 173, HEAVY, 126 }, Look { "玄冠蓝袍", 168, WIND, 131 },
    Look { "重甲紫裘", 191, HEAVY, 141 }, Look { "银甲白氅", 181, LONG, 144 },
    Look { "灰裘赭衣", 180, HEAVY, 124 }, Look { "黄袍朱缘", 172, ARC, 122 },
];
