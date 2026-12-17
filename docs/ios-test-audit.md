# iOS 测试取舍

目标是让测试挡住发布事故，而不是比较测试数量。剪掉重复路径，保留顺序、权限、持久化及真实 UI 入口的不同失效模式。模拟器不用用户笔记和账号。

| 处置 | 旧用例或场景 | 替代断言、理由和运行时机 |
| --- | --- | --- |
| 合并 | `InteropTests.testVersion5ReadAndRejectBrokenChunks` + `testChunkedArchivePreservesAllPreviewsAndNumericCells` | `testChunkedArchiveRoundTripAndMalformedInput` 同验多页、数值与前导零、分块长度和非法长度、截断、尾随垃圾；仍读取独立构造的 v5 样本，不把编码器和解码器互相同意当作跨端兼容。冒烟、全量。 |
| 删除重复 | `InteropTests.testShapeRecognition` | `InkModelTests.testWebShapesAndWindingCue` 已用有抖动的线条检查形状类别、几何值、调节后结果及无拟合/无触发的对照；在同一处补两端点断言。全量。跨端导入几何仍由 `WebInkTests.testHeldShapeUsesFittedGeometry` 验证。 |
| 合并 | `BoardTests.testRecoveryUsesLastAtomicSnapshotWithoutWritingOverOriginal` + `testIncompleteJournalAndPreviousCopy` | `testCorruptJournalRecoversPreviousBaseAndSuffixWithoutOverwriting` 通过真实磁盘日志，恢复上个快照与其增量，检查新副本、倍率、两道笔迹、损坏日志与原快照字节未改，并拒绝对非当前笔记重复恢复。单独保留 `testBrokenFileCannotBeOverwrittenByBackgroundSave`，它检查画板控制器的写保护，不是备份恢复。全量。 |
| 合并并补缺 | `SearchTests.testNoVisionForBlankBoardAndNoArchivedResults` + `testRecordingSearchRespectsLocalOnlyFilterWithWarmIndex` | `testWarmIndexRespectsRecordingAndArchivePrivacy` 保留空笔迹分块断言；真实索引先命中合成录音内容，再验证关闭录音来源后无命中、归档后在尚未清缓存时也无命中。之前空画板即使错误查询也会返回空，不足以检查隐私。冒烟、全量。 |
| 合并与降频 | `testPaddleSmallRealDetectionAndRecognition`、`testPaddleMediumRealChineseRecognition`、`testPaddleEnhancedRealChineseRecognitionAndVerifiedReuse` | `testLivePaddleModelsAndVerifiedCacheReuse` 用三个有名称的参数保留实际数字/中文识别及校验过的缓存不重下。模型来自外部 CDN，移到显式 `ios/ci/test.sh ocr`，修改模型、下载清单或 OCR 引擎时单独运行。解码、损坏校验、来源限制仍在离线全量中。 |
| 删重复步骤 | `WritingTests.testFingerDrawUndoAndReopen` 原来分别在普通倍率和 13% 冷启动 | 保留普通倍率真实缩放、落笔、撤销/重做；保留更易出错的 13% 再写第二笔、退后台、结束 App 和重开检查，不再为相同的保存/重载入口启动 App 两次。普通倍率数值恢复仍由 `BoardTests.testAutosaveAndRecovery` 验证。全量、预览。 |
| 新增 | 主文件丢失但上次快照仍在 | `testMissingPrimaryIsNotAnEmptyNotebookAndRecoveryPreservesPDFAndInk` 用真实临时文件确认报损坏而非读成空白、恢复到新笔记、原始 PDF 字节和可编辑页内 PencilKit 批注不变、不会补写原笔记路径。冒烟、全量。 |
| 晋级冒烟 | PDF 页内笔迹恢复后首次续写、云端并发同改、助教覆写许可 | `testAutosaveCheckpointsRestoredPageInkBeforeNewStrokes` 验证 UI 控制器确实把旧笔迹存入可恢复快照；保留绑定到特定版本的云冲突决议和助教单独同意，避免静默覆盖。冒烟、全量。 |
| 转到全量 | 固定等待的过期保存竞争、损坏文件写保护、真实触点的预测剔除、旋转 PDF/边栏回滚、检索重建 | 分别由 `testSaveBeforeSwitchWinsAgainstQueuedSnapshot`、`testBrokenFileCannotBeOverwrittenByBackgroundSave`、`testRealSamplesKeepCorrectionsButExcludePredictions`、`testPageInkRoundTripRotationGutterAndCorruptRollback` 和 `testCacheReplacedOnAtomicSave` 保留，不删除独特边界。冒烟改用更贴近丢笔、隐私与可读恢复的用例。 |

同仓 PR 的冒烟选 8 个本机用例，不启动 UI 测试。main 与标签验证仍用完整的**离线**单元和 UI 测试；标签只可复用同提交成功的 main 全量。指定分支的预览在同一离线测试之外导出展示附件。不在普通测试中写出用于展示的跨端文件。PR 不用模型下载测试代替本地模拟器结果；真机压感、触控笔延迟和 iCloud 权限仍需在设备上单独验证。
