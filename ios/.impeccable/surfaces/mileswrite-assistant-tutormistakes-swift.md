---
version: 1
slug: "mileswrite-assistant-tutormistakes-swift"
primary_target: "MilesWrite/Assistant/TutorMistakes.swift"
related_targets: ["MilesWrite/Assistant/QuestionBoard.swift","MilesWrite/App/HomeView.swift"]
---

# iPad 题目本

Mode: Operate. 原生应用扩展。学习者从书架、助教和圈选操作查看及整理练习。

## Direction contract

**THESIS** 每道题只放一次，分类与复习都回到同一位置。

**OWN-WORLD** 沿用已有纸张、墨色、原生 SF Symbols 和画板工具条，主色标出当前工具，状态带文字。适配深色、动态字体与分屏。

**STORY** 打开题目本，找到题目，写解法，揭开订正，回到原题。未知结果可手动确认。

**FIRST VIEWPORT** 原生画板铺满可用区域。上方为返回、分类和定位，下方保留手写工具。未收题时保留空纸，直接提供加入入口。筛选定位保持题块相对位置。

**FORM** seed: none (pinned). 用户明确要求“题目本本身自己就是一个白板，每个用户都有”。沿用主画板与现有复习页面。

**FINISH** unreviewed and undocumented is unfinished; this build ends with the finish review, the verdict, DESIGN.md, and every shipping raster carrying its provenance
