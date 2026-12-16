"""Real selector timing on independent, synthetic control sets. No OS actions."""

from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
from statistics import median
from time import perf_counter

ROOT = Path(__file__).resolve().parents[2]
module = spec_from_file_location("selector", ROOT / "Resources/LocalModel.py")
selector = module_from_spec(module)
module.loader.exec_module(selector)

# Each test is phrased independently of the poster controls and app examples.
TASKS = [
    (
        "编辑",
        ["另存为", "查找", "替换", "撤销", "字体", "页边距", "导出为 PDF", "打印"],
        [
            ("生成一份可以阅读的PDF文件", 7),
            ("调整纸张边缘的留白", 6),
            ("上一步弄错了想恢复", 4),
            ("把文件存到别的位置", 1),
        ],
    ),
    (
        "影音",
        ["播放", "暂停", "音量", "全屏", "字幕", "倍速", "下一集", "播放列表"],
        [
            ("台词听不清，想在下面看文字", 5),
            ("我想加快视频的播放速度", 6),
            ("能把播放器放到整个屏幕上吗", 4),
            ("让我看后面那一集", 7),
        ],
    ),
    (
        "日程",
        ["日", "周", "月", "今天", "添加日程", "搜索", "共享日历", "偏好设置"],
        [
            ("我想一次看七天的安排", 2),
            ("能否回到当天的日期", 4),
            ("我想创建一个新的约会", 5),
            ("想找到之前的一场会议", 6),
        ],
    ),
]


# Not used for prompt selection. 12 new goals and three no-match controls.
HOLDOUT = [
    (
        "相片",
        ["裁剪", "旋转", "曝光", "对比度", "黑白", "原图", "人像", "镜像"],
        [
            ("把画面四周多余的部分切掉", 1),
            ("希望照片没有颜色", 5),
            ("看看没处理过的样子", 6),
            ("这张照片方向不对，想转九十度", 2),
            ("给我的音乐换个节奏", 0),
        ],
    ),
    (
        "地图",
        ["公交", "驾车", "步行", "当前位置", "卫星图", "收藏", "骑行", "路线"],
        [
            ("我准备走着过去", 3),
            ("想知道我人现在在哪里", 4),
            ("想看从太空拍到的真实地貌", 5),
            ("我打算骑自行车去那里", 7),
            ("我的耳机声音太小了", 0),
        ],
    ),
    (
        "表格",
        ["合并单元格", "冻结首行", "求和", "筛选", "排序", "插入图表", "增大小数位数", "自动换行"],
        [
            ("我想把这一列的金额都加起来", 3),
            ("往下翻的时候表头最好一直显示", 2),
            ("把数据按从大到小排列", 5),
            ("数字想用柱状图来展示", 6),
            ("设置一个早上七点的闹钟", 0),
        ],
    ),
]


# Kept separate from the two initial sets used during development.
VALIDATION = [
    (
        "通话",
        ["静音", "关闭摄像头", "共享屏幕", "聊天", "举手", "参会者", "切换扬声器", "背景虚化"],
        [
            ("我不想让别人听见我的声音", 1),
            ("我希望大家能看到电脑上的演示", 3),
            ("我想给会议里的同事发文字", 4),
            ("想看看都有哪些人来了", 6),
            ("希望别人看不清我身后的房间", 8),
            ("我想查看我的航班动态", 0),
        ],
    ),
    (
        "绘图",
        ["画笔", "橡皮擦", "取色器", "矩形", "椭圆", "文字", "图层", "填充"],
        [
            ("在已有画面上吸取一种颜色", 3),
            ("想把画错的几笔擦干净", 2),
            ("我想画个长方形", 4),
            ("给这幅图加几句话", 6),
            ("想看看哪些内容叠在上面", 7),
            ("把人民币换算成美元", 0),
        ],
    ),
    (
        "阅读",
        ["目录", "书签", "笔记", "夜间模式", "增大字号", "朗读", "上一章", "下一章"],
        [
            ("这些字太小了，想看大一点", 5),
            ("我想听这本书", 6),
            ("让我接着看下一部分", 8),
            ("晚上读书想要深色背景", 4),
            ("我想快速浏览各章标题", 1),
            ("我想要一张步行路线图", 0),
        ],
    ),
]


def case(name, labels):
    return {
        "scope": name,
        "goal": "",
        "intent": "click",
        "observations": [
            {"name": label, "id": "#" + str(i + 1), "state": "", "help": "按钮", "role": "button"}
            for i, label in enumerate(labels)
        ],
    }


def run():
    began = perf_counter()
    engine = selector.Router(ROOT / ".local/model")
    engine.fallback()
    print("model load ms", round((perf_counter() - began) * 1000), flush=True)
    # Compile once, using unrelated labels. Neither arm reuses this prefix.
    engine.choose(dict(case("预热", ["红色", "蓝色"]), goal="海水的颜色"))
    for group, tasks in (("development", TASKS), ("holdout", HOLDOUT), ("validation", VALIDATION)):
        print(group, flush=True)
        compare(engine, tasks)


def compare(engine, tasks):
    totals = {"fresh": [], "prepared": []}
    correct = mismatch = declined = no_match = fast = 0
    for name, labels, goals in tasks:
        packet = case(name, labels)
        for index, (question, label) in enumerate(goals):
            results = {}
            for mode in ("fresh", "prepared") if index % 2 == 0 else ("prepared", "fresh"):
                engine.reset()
                if mode == "prepared":
                    engine.choose(dict(packet, intent="prepare"))
                start = perf_counter()
                value = engine.choose(dict(packet, goal=question))["value"]
                totals[mode].append(round((perf_counter() - start) * 1000))
                results[mode] = value if value.startswith("#") else "abstain"
            fast += engine.route == "BGE"
            mismatch += results["fresh"] != results["prepared"]
            if label:
                correct += results["prepared"] == f"#{label}"
            else:
                no_match += 1
                declined += results["prepared"] == "abstain"
            print(
                name,
                engine.route,
                question,
                "expected",
                label,
                results["fresh"],
                results["prepared"],
                totals["fresh"][-1],
                totals["prepared"][-1],
                flush=True,
            )
    print(
        "matched",
        correct,
        "/",
        len(totals["fresh"]) - no_match,
        "declined unsupported",
        declined,
        "/",
        no_match,
        "changed",
        mismatch,
        "fast route",
        fast,
    )
    print("p50 after submission ms", {k: median(v) for k, v in totals.items()})
    if mismatch:
        raise SystemExit("A prepared result diverged from the uncached run")


if __name__ == "__main__":
    run()
