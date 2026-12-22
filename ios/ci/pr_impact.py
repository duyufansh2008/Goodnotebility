"""Reviewed source inventory and additive XCTest dependencies for the PR lane.

This is a lower bound, not a Swift call graph. A new source is not admitted
by merely living next to a reviewed file. Cross-domain edits always use full.
"""

# Stems of existing files reviewed for this route (not glob patterns).
SOURCES = {
    "App": frozenset(("HomeCopy", "HomeView", "ShelfThumbnail", "ShelfNavigation", "ShelfInventory", "PersonalShelf")),
    # Only layout and local controls. Shared state, native delegates, file
    # ownership, permission handling and editor lifetimes stay on full.
    "Canvas": frozenset(("DeskLayout", "DeskToolbar")),
    "Assistant": frozenset((
        "AssistantBlocks AssistantInteractive AssistantPanel AssistantService "
        "AssistantTools AssistantWorkbook OnDeviceTutor QuestionBoard QuestionIntake "
        "QuestionLayout QuestionLedger QuestionMemory QuestionRecord TutorCompletion "
        "TutorDelivery TutorDiagramLayout TutorDictation TutorDraft TutorFrame "
        "TutorIntent TutorLesson TutorMemory TutorMistakes TutorModelSettings TutorNib "
        "TutorPhotos TutorPlot TutorPractice TutorPreview TutorRelayWeb TutorSources "
        "TutorStudio TutorStudyPlan TutorStyle TutorWeb "
        "TutorReplyFeedback TutorRequestState TutorSpeech"
    ).split()),
    "Ink": frozenset((
        "BrushPalette EquationSheet GraphDrawing GraphExpression GraphSketch "
        "GraphStudio GraphTools InkArrangement InkModel InkModelShape InkRecognition "
        "InkTiles Instrument MathGraph PencilTrace StrokeAssist WebInk"
    ).split()),
    "Documents": frozenset((
        "DocsImport DocsPackage DocsReader DocsRender Notability"
    ).split()),
    "Journal": frozenset(("JournalCanvas", "JournalModel", "JournalView")),
    "Settings": frozenset((
        "DeviceReport DiagnosticSamples PerformanceDiagnostics ReleaseNotice "
        "SettingsScreen SettingsTutorial VersionSettings"
    ).split()),
    "Sync": frozenset((
        "CloudAccount CloudArchive CloudBrowserAuthorization CloudCheckpoint CloudDrive "
        "CloudMerge CloudPanel DrivePreferences DriveV2BackupPanel DriveV2Lab "
        "DriveV2Replay DriveV2Staging ICloudAutoBackup ICloudBackupPanel "
        "ICloudBackupStore NativeApple NativeGoogle NotebookMirror NotebookMirrorPanel"
    ).split()),
    "Search": frozenset((
        "DigitalInkReader Handwriting InkPreferences OCRManagedPacks SearchIndex "
        "SearchResults SearchMatching SearchContent SearchResources SearchInkLines "
        "SearchModel SearchPaddle SearchStore SearchView SemanticSearch"
    ).split()),
}

# (suite, Swift type defined in the source and used in an existing XCTest).
# The offline contract checks these witnesses in source and in test bodies.
WITNESSES = {
    "App/ShelfNavigation": (("SettingsTests", "ShelfNavigation"),),
    "App/ShelfInventory": (
        ("BoardTests", "ShelfCategoryLabels"),
        ("SettingsTests", "ShelfInventory"),
    ),
    "Canvas/DeskLayout": (
        ("SettingsTests", "DeskLayout"),
    ),
    "Assistant/TutorRequestState": (
        ("AssistantSessionTests", "TutorRequestState"),
    ),
    "Assistant/AssistantBlocks": (
        ("DocsTests", "TutorTextRenderer"),
    ),
    "Assistant/AssistantService": (
        ("CloudTests", "TutorDisclosure"),
        ("DocsTests", "Tutor"),
        ("PencilTests", "Tutor"),
        ("SettingsTests", "TutorTurn"),
    ),
    "Assistant/AssistantTools": (
        ("DocsTests", "TutorCatalog"),
        ("PencilTests", "TutorCatalog"),
    ),
    "Assistant/AssistantWorkbook": (
        ("BoardTests", "SheetFormula"),
        ("DocsTests", "SheetFormula"),
    ),
    "Assistant/TutorCompletion": (
        ("PencilTests", "TutorPrompts"),
    ),
    "Assistant/TutorDraft": (
        ("PencilTests", "TutorPlanner"),
    ),
    "Assistant/TutorIntent": (
        ("PencilTests", "TutorStep"),
        ("SettingsTests", "TutorStep"),
    ),
    "Assistant/TutorLesson": (
        ("PencilTests", "TutorDiagram"),
    ),
    "Assistant/TutorMemory": (
        ("DocsTests", "TutorArchive"),
    ),
    "Assistant/TutorSources": (
        ("DocsTests", "TutorSources"),
    ),
    "Ink/EquationSheet": (
        ("TutorStudioTests", "InkMath"),
    ),
    "Ink/InkModel": (
        ("CloudTests", "InkModel"),
        ("DocsTests", "InkModel"),
    ),
    "Ink/Instrument": (
        ("DocsTests", "Instrument"),
        ("SettingsTests", "Instrument"),
    ),
    "Ink/MathGraph": (
        ("SearchTests", "GraphArchive"),
    ),
    "Ink/PencilTrace": (
        ("CloudTests", "PencilPressure"),
    ),
    "Documents/DocsImport": (
        ("AssistantTests", "DocumentError"),
        ("NativeServicesTests", "DocumentError"),
        ("PencilTests", "Documents"),
    ),
    "Documents/DocsPackage": (
        ("AssistantTests", "DocumentPackage"),
    ),
    "Settings/DiagnosticSamples": (
        ("PencilTests", "DiagnosticHistory"),
    ),
    "Sync/CloudAccount": (
        ("BoardTests", "CloudAccount"),
        ("SettingsTests", "CloudAccount"),
    ),
    "Sync/CloudArchive": (
        ("DocsTests", "CloudArchive"),
    ),
    "Search/Handwriting": (
        ("PencilTests", "InkCorrections"),
    ),
    "Search/SearchIndex": (
        ("DocsTests", "BoardSearchIndex"),
    ),
    "Search/SearchPaddle": (
        ("SettingsTests", "PaddleSearch"),
    ),
}
