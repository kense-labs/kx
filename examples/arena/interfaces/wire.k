namespace wire;

import examples.arena.domain.roster;

import src.domain.ecs;
import examples.arena.domain.duel;

fn encode(w: const ecs::World&, out: u8[>..]&) {
    format(out, w.tick, ",", ecs::get(w, 0, duel::END).x);
    for i in 2 {
        for k in duel::FIELDS {
            let value = ecs::get(w, i + 1, k);
            format(out, ",", value.x, ",", value.y);
        }
    }
    let item = ecs::get(w, 0, duel::SUPPLY);
    let pos = ecs::get(w, 0, duel::DROP_POS);
    format(out, ",", item.x, ",", item.y, ",", pos.x, ",", pos.y);
}

fn numbers(s: const u8[:], out: i64[>..]&) -> bool {
    var n: i64 = 0;
    var digits: i64 = 0;
    for c in s {
        if c == ',' {
            if digits == 0 { return false; }
            out.push(n);
            n = 0;
            digits = 0;
        } else {
            if c < '0' || c > '9' || digits >= 15 { return false; }
            n = n * 10 + c - 48;
            digits += 1;
        }
    }
    if digits == 0 { return false; }
    out.push(n);
    return true;
}

fn restore(w: ecs::World&, data: const i64[:]) {
    assert(data.len == duel::STATE_SIZE);
    let last = duel::STATE_SIZE - 4;
    ecs::put(w, 0, duel::SUPPLY, data[last], data[last + 1]);
    ecs::put(w, 0, duel::DROP_POS, data[last + 2], data[last + 3]);
    w.tick = data[0];
    ecs::put(w, 0, duel::END, data[1]);
    for i in 2 {
        let id = ecs::spawn(w);
        for k in duel::FIELDS {
            let index = 2 + i * 2 * duel::FIELDS + k * 2;
            ecs::put(w, id, k, data[index], data[index + 1]);
        }
    }
}

fn describe(id: i64, out: u8[>..]&) {
    let s = roster::skill(id);
    format(out, "[", s.reach, ",", s.damage, ",", s.cost, ",", s.cooldown, ",",
        s.style, ",", s.route, ",", s.finish, ",", s.power, ",");
    if id == 0 { out.append("\"曹操\",\"魏武扬威\",\"乌巢夜袭\",\"guard\"]"); }
    if id == 1 { out.append("\"曹丕\",\"驰射\",\"逐风争先\",\"rider\"]"); }
    if id == 2 { out.append("\"张辽\",\"逍遥破阵\",\"合肥震胆\",\"guard\"]"); }
    if id == 3 { out.append("\"张郃\",\"飞隼斜击\",\"巧变连环\",\"rider\"]"); }
    if id == 4 { out.append("\"夏侯惇\",\"督屯\",\"陂塘固守\",\"veteran\"]"); }
    if id == 5 { out.append("\"郭嘉\",\"料敌\",\"十胜奇谋\",\"sage\"]"); }
    if id == 6 { out.append("\"许褚\",\"虎痴震地\",\"潼关卫主\",\"titan\"]"); }
    if id == 7 { out.append("\"徐晃\",\"长驱直入\",\"樊城解围\",\"guard\"]"); }
    if id == 8 { out.append("\"典韦\",\"当门拒敌\",\"宛城死守\",\"titan\"]"); }
    if id == 9 { out.append("\"曹仁\",\"铁壁\",\"江陵回天\",\"guard\"]"); }
    if id == 10 { out.append("\"赵云\",\"龙胆\",\"长坂回龙\",\"rider\"]"); }
    if id == 11 { out.append("\"姜维\",\"星驰\",\"剑阁连峰\",\"rider\"]"); }
    if id == 12 { out.append("\"关羽\",\"江月断流\",\"白马破围\",\"veteran\"]"); }
    if id == 13 { out.append("\"魏延\",\"子午奇兵\",\"汉中奇袭\",\"guard\"]"); }
    if id == 14 { out.append("\"黄忠\",\"定军先登\",\"推锋必进\",\"veteran\"]"); }
    if id == 15 { out.append("\"诸葛亮\",\"八阵锁云\",\"连营节制\",\"sage\"]"); }
    if id == 16 { out.append("\"张飞\",\"当阳喝断\",\"燕人破胆\",\"titan\"]"); }
    if id == 17 { out.append("\"马超\",\"锦骑突阵\",\"潼关奔雷\",\"rider\"]"); }
    if id == 18 { out.append("\"马岱\",\"凉州疾风\",\"追截断道\",\"guard\"]"); }
    if id == 19 { out.append("\"刘备\",\"川流归心\",\"仁德同袍\",\"veteran\"]"); }
    if id == 20 { out.append("\"孙坚\",\"赤帻猛虎\",\"江东破虏\",\"guard\"]"); }
    if id == 21 { out.append("\"陆逊\",\"火烧连营\",\"夷陵焚阵\",\"sage\"]"); }
    if id == 22 { out.append("\"甘宁\",\"锦帆突袭\",\"百骑劫营\",\"guard\"]"); }
    if id == 23 { out.append("\"太史慈\",\"弦月追风\",\"神亭迎击\",\"rider\"]"); }
    if id == 24 { out.append("\"黄盖\",\"诈降纵火\",\"赤壁火船\",\"veteran\"]"); }
    if id == 25 { out.append("\"周瑜\",\"赤壁决策\",\"长江烈焰\",\"sage\"]"); }
    if id == 26 { out.append("\"周泰\",\"不屈\",\"九死护主\",\"titan\"]"); }
    if id == 27 { out.append("\"凌统\",\"流星掠阵\",\"江上惊澜\",\"rider\"]"); }
    if id == 28 { out.append("\"吕蒙\",\"白衣渡江\",\"伏波擒月\",\"guard\"]"); }
    if id == 29 { out.append("\"孙策\",\"霸王凌云\",\"江东横扫\",\"rider\"]"); }
    if id == 30 { out.append("\"吕布\",\"骁骑突阵\",\"常山驰破\",\"veteran\"]"); }
    if id == 31 { out.append("\"袁绍\",\"河北扬旌\",\"四州齐进\",\"guard\"]"); }
    if id == 32 { out.append("\"高顺\",\"陷阵\",\"破垒无前\",\"guard\"]"); }
    if id == 33 { out.append("\"张绣\",\"北地回锋\",\"宛城夜袭\",\"rider\"]"); }
    if id == 34 { out.append("\"韩遂\",\"西凉飞沙\",\"河湟断流\",\"veteran\"]"); }
    if id == 35 { out.append("\"陈宫\",\"分兵设伏\",\"下邳困阵\",\"sage\"]"); }
    if id == 36 { out.append("\"董卓\",\"暴震\",\"洛阳倾覆\",\"titan\"]"); }
    if id == 37 { out.append("\"公孙瓒\",\"白马义从\",\"界桥奔袭\",\"rider\"]"); }
    if id == 38 { out.append("\"马腾\",\"铁骑破空\",\"西陲风暴\",\"veteran\"]"); }
    if id == 39 { out.append("\"袁术\",\"淮南孤注\",\"寿春逆势\",\"guard\"]"); }
}
