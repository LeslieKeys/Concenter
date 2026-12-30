import Foundation

/// Curated Chinese clinical & pharmacopoeia terminology lexicon used to:
/// 1) Boost iOS Vision `customWords` recognition;
/// 2) Correct 1-character OCR homoglyph typos across departments, diagnoses, drugs, labs, and standard clinical phrases;
/// 3) Provide domain anchor hints for optional DeepSeek second-pass clinical proofreading.
enum MedicalTerminologyLexicon {
    nonisolated static let departments: [String] = [
        "成瘾和疼痛", "心身医学科", "精神科", "临床心理科", "心理咨询科", "睡眠医学中心", "睡眠障碍门诊",
        "情感障碍科", "焦虑障碍门诊", "儿少精神科", "老年精神科", "神经内科", "神经外科",
        "心血管内科", "呼吸内科", "呼吸与危重症医学科", "消化内科", "内分泌科", "肾脏内科", "血液内科",
        "风湿免疫科", "感染科", "肿瘤内科", "普通外科", "骨科", "泌尿外科", "胸外科", "心外科",
        "皮肤科", "皮肤性病科", "眼科", "耳鼻咽喉科", "耳鼻咽喉头颈外科", "口腔科",
        "妇产科", "妇科", "产科", "儿科", "新生儿科", "急诊科", "全科医学科", "全科", "疼痛科",
        "康复医学科", "中医科", "中西医结合科", "营养科", "体检中心", "健康管理中心"
    ]

    nonisolated static let diagnoses: [String] = [
        "注意缺陷与多动障碍", "注意缺陷多动障碍", "抑郁发作", "中度抑郁发作", "重度抑郁发作",
        "复发性抑郁障碍", "双相情感障碍", "广泛性焦虑障碍", "惊恐障碍", "社交焦虑障碍",
        "强迫障碍", "强迫症", "创伤后应激障碍", "适应障碍", "躯体化障碍", "躯体形式障碍",
        "失眠障碍", "非器质性失眠症", "睡眠觉醒节律障碍", "精神分裂症", "分裂情感性障碍",
        "物质使用障碍", "药物滥用", "镇静催眠药依赖", "酒精依赖综合征",
        "偏头痛", "紧张型头痛", "三叉神经痛", "癫痫", "脑梗死", "短暂性脑缺血发作", "帕金森病",
        "高血压病", "原发性高血压", "冠心病", "心律失常", "窦性心动过速", "心房颤动",
        "2型糖尿病", "甲状腺功能减退", "甲状腺功能亢进", "高脂血症", "高尿酸血症", "痛风",
        "支气管哮喘", "过敏性哮喘", "急性支气管炎", "社区获得性肺炎", "过敏性鼻炎", "慢性咽炎",
        "慢性胃炎", "胃食管反流病", "消化性溃疡", "功能性消化不良", "肠易激综合征",
        "特应性皮炎", "过敏性皮炎", "接触性皮炎", "湿疹", "荨麻疹", "痤疮", "银屑病",
        "缺铁性贫血", "脂肪肝", "慢性肾脏病", "泌尿系感染", "腰椎间盘突出症", "颈椎病"
    ]

    nonisolated static let drugs: [String] = [
        // Psychotropic / Neurology / Sleep
        "氟伏沙明", "马来酸氟伏沙明", "舍曲林", "盐酸舍曲林", "氟西汀", "盐酸氟西汀",
        "帕罗西汀", "西酞普兰", "艾司西酞普兰", "草酸艾司西酞普兰",
        "文拉法辛", "盐酸文拉法辛", "度洛西汀", "盐酸度洛西汀", "米氮平", "曲唑酮", "盐酸曲唑酮",
        "安非他酮", "阿戈美拉汀", "伏硫西汀",
        "喹硫平", "富马酸喹硫平", "奥氮平", "利培酮", "阿立哌唑", "氨磺必利", "帕利哌酮", "齐拉西酮", "氯氮平",
        "丙戊酸钠", "丙戊酸镁", "拉莫三嗪", "碳酸锂", "奥卡西平", "卡马西平", "左乙拉西坦", "托吡酯",
        "艾司唑仑", "劳拉西泮", "氯硝西泮", "阿普唑仑", "地西泮", "奥沙西泮", "咪达唑仑",
        "唑吡坦", "酒石酸唑吡坦", "思诺思", "右佐匹克隆", "佐匹克隆", "扎来普隆", "褪黑素", "雷美替胺",
        "哌甲酯", "盐酸哌甲酯", "专注达", "托莫西汀", "盐酸托莫西汀", "择思达",
        "坦度螺酮", "丁螺环酮", "普瑞巴林", "加巴喷丁", "普萘洛尔", "苯海索", "美金刚", "多奈哌齐",
        // Common General / Internal / Respiratory / Dermatology
        "布洛芬", "对乙酰氨基酚", "泰诺林", "泰诺", "阿司匹林", "塞来昔布", "双氯芬酸钠", "洛索洛芬钠",
        "阿莫西林", "阿莫西林克拉维酸钾", "头孢克洛", "头孢呋辛", "头孢地尼", "阿奇霉素", "左氧氟沙星", "莫西沙星",
        "奥美拉唑", "艾司奥美拉唑", "雷贝拉唑", "泮托拉唑", "法莫替丁", "铝碳酸镁", "莫沙必利", "多潘立酮",
        "二甲双胍", "阿卡波糖", "恩格列净", "达格列净", "格列美脲", "左甲状腺素钠", "优甲乐",
        "氨氯地平", "硝苯地平", "缬沙坦", "厄贝沙坦", "美托洛尔", "阿托伐他汀", "瑞舒伐他汀", "氯吡格雷",
        "氯雷他定", "地氯雷他定", "西替利嗪", "左西替利嗪", "孟鲁司特钠", "布地奈德", "沙丁胺醇", "福莫特罗",
        "糠酸莫米松", "卤米松", "莫匹罗星", "夫西地酸", "维生素B12", "甲钴胺", "维生素D3", "叶酸",
        "氯化钠注射液", "生理盐水", "酒石酸唑吡坦片"
    ]

    nonisolated static let labAndExams: [String] = [
        "血常规", "尿常规", "大便常规", "生化常规", "肝肾功能", "肝功能", "肝功能组合", "肾功能",
        "肌酐测定", "尿素测定", "血清尿酸测定", "视黄醇结合蛋白测定",
        "电解质", "血脂四项", "空腹血糖", "糖化血红蛋白", "甲状腺功能五项", "甲状腺功能",
        "凝血功能", "心肌酶谱", "C反应蛋白", "血沉", "血药浓度监测", "锂盐血药浓度",
        "心电图", "动态心电图", "脑电图", "视频脑电图", "多导睡眠监测", "经颅多普勒",
        "头颅CT", "头颅MRI", "胸部CT", "腹部B超", "甲状腺B超", "心脏彩超", "心理测评", "量表评估"
    ]

    nonisolated static let clinicalPhrases: [String] = [
        "意识清", "接触合作", "未引出幻觉妄想", "情绪稳定", "自知力部分", "自知力完整", "自知力缺乏",
        "否认高血压", "否认糖尿病", "否认药物过敏史", "药物过敏史", "青霉素过敏", "头孢类过敏",
        "戒断反应", "癫痫发作", "精神药品处方用量", "住院戒断依赖药物",
        "心理疏导", "请遵医嘱服药", "勿自行减量或停药", "定期门诊随访", "定期来院复诊",
        "防止冲动", "必要时住院治疗", "定期监测血常规", "血液学指标和心电图",
        "必要时外院相关科室就诊", "病假单建议休息全天", "规律服药", "避免饮酒",
        "既往体健", "否认过敏史", "神志清楚", "呼吸平稳", "两肺未闻及干湿罗音",
        "肠鸣音无亢进", "四肢肌力可", "病理征未引出", "不适随诊", "注意适度运动", "保持心情愉悦"
    ]

    /// Combined deduplicated vocabulary for Vision `customWords` and fuzzy correction.
    nonisolated static func allTerms(including customDrugNames: [String] = []) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for word in customDrugNames + drugs + departments + diagnoses + labAndExams + clinicalPhrases {
            let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= 2, seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    /// Returns deduplicated clinical/drug terms from the lexicon that appear in `text`.
    nonisolated static func matchedTerms(in text: String, customDrugNames: [String] = []) -> [String] {
        guard !text.isEmpty else { return [] }
        let terms = allTerms(including: customDrugNames)
        return terms.filter { text.contains($0) }
    }
}
