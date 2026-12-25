// Every word the app shows, in the seven languages of the original.
import Foundation
import MeltCore

enum Language: String, CaseIterable, Identifiable {
    case en, ja, zh = "zh-Hans", ko, de, fr, es
    var id: String { rawValue }
    /// Always written in the language itself.
    var name: String {
        switch self {
        case .ja: return "日本語"
        case .en: return "English"
        case .zh: return "简体中文"
        case .ko: return "한국어"
        case .de: return "Deutsch"
        case .fr: return "Français"
        case .es: return "Español"
        }
    }
    static let key = "language"
    /// The choice made in the app, else English, whatever the Mac speaks.
    static func current() -> Language {
        first(of: [ProcessInfo.processInfo.environment["MELT_LANG"], UserDefaults.standard.string(forKey: key)].compactMap { $0 })
    }
    static func first(of wanted: [String]) -> Language {
        for w in wanted { if let l = allCases.first(where: { w.lowercased().hasPrefix($0.rawValue.prefix(2)) }) { return l } }
        return .en
    }
    /// The menu items and dialogs that come from the system would speak the language of the Mac. This has to be said
    /// before the app starts, so they follow a new choice from the next start on. Nothing is written to the settings.
    func tellSystem() {
        var d = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        d["AppleLanguages"] = [rawValue]
        UserDefaults.standard.setVolatileDomain(d, forName: UserDefaults.argumentDomain)
    }
}

enum Str {
    static var language = Language.current()
    static var japanese: Bool { language == .ja }
    static func t(_ en: String, _ ja: String, _ zh: String, _ ko: String, _ de: String, _ fr: String, _ es: String) -> String {
        switch language {
        case .en: return en
        case .ja: return ja
        case .zh: return zh
        case .ko: return ko
        case .de: return de
        case .fr: return fr
        case .es: return es
        }
    }

    static var appName: String { "Melt 3D" }
    static var untitled: String { t("Untitled", "名前なし", "未命名", "제목 없음", "Ohne Titel", "Sans titre", "Sin título") }
    static var edited: String { t("Edited", "未保存", "未保存", "저장 안 됨", "Bearbeitet", "Modifié", "Editado") }
    static var file: String { t("File", "ファイル", "文件", "파일", "Datei", "Fichier", "Archivo") }
    static var new: String { t("New", "新規", "新建", "새로 만들기", "Neu", "Nouveau", "Nuevo") }
    static var open: String { t("Open", "開く", "打开", "열기", "Öffnen", "Ouvrir", "Abrir") }
    static var save: String { t("Save", "保存", "保存", "저장", "Sichern", "Enregistrer", "Guardar") }
    static var saveAs: String { t("Save As…", "別名で保存…", "另存为…", "다른 이름으로 저장…", "Sichern unter …", "Enregistrer sous…", "Guardar como…") }
    static var library: String { t("Library", "見本", "模型库", "견본", "Vorlagen", "Modèles", "Modelos") }
    static var export: String { t("Export", "書き出し", "导出", "내보내기", "Exportieren", "Exporter", "Exportar") }
    static var undo: String { t("Undo", "元に戻す", "撤销", "실행 취소", "Widerrufen", "Annuler", "Deshacer") }
    static var redo: String { t("Redo", "やり直す", "重做", "다시 실행", "Wiederholen", "Rétablir", "Rehacer") }
    static var help: String { Device.touch ? t("Gestures", "指の使い方", "手势", "손동작", "Gesten", "Gestes", "Gestos") : t("Mouse and keys", "マウスとキーの使い方", "鼠标与按键", "마우스와 키", "Maus und Tasten", "Souris et touches", "Ratón y teclas") }
    static var tutorial: String { t("Tutorial", "チュートリアル", "教程", "튜토리얼", "Einführung", "Tutoriel", "Tutorial") }
    static var languageMenu: String { t("Language", "言語", "语言", "언어", "Sprache", "Langue", "Idioma") }
    static var close: String { t("Close", "閉じる", "关闭", "닫기", "Schließen", "Fermer", "Cerrar") }
    static var cancel: String { t("Cancel", "キャンセル", "取消", "취소", "Abbrechen", "Annuler", "Cancelar") }
    static var dontSave: String { t("Don't Save", "保存しない", "不保存", "저장 안 함", "Nicht sichern", "Ne pas enregistrer", "No guardar") }
    static func saveChanges(_ name: String) -> String {
        t("Save changes to “\(name)”?", "「\(name)」の変更を保存しますか？", "要保存对“\(name)”的更改吗？", "‘\(name)’의 변경 사항을 저장할까요?",
          "Änderungen an „\(name)“ sichern?", "Enregistrer les modifications de « \(name) » ?", "¿Guardar los cambios de «\(name)»?")
    }
    static var saveChangesInfo: String {
        t("If you don't save, your changes are lost.", "保存しないと変更は消えます。", "如果不保存，更改将会丢失。", "저장하지 않으면 변경 사항이 사라집니다.",
          "Ohne Sichern gehen die Änderungen verloren.", "Sans enregistrement, vos modifications seront perdues.", "Si no guardas, se perderán los cambios.")
    }
    static var cannotOpen: String {
        t("This file could not be opened", "このファイルは開けませんでした", "无法打开此文件", "이 파일을 열 수 없습니다", "Diese Datei konnte nicht geöffnet werden", "Impossible d'ouvrir ce fichier", "No se pudo abrir este archivo")
    }
    static var cannotSave: String {
        t("The file could not be saved", "保存できませんでした", "无法保存文件", "파일을 저장할 수 없습니다", "Die Datei konnte nicht gesichert werden", "Impossible d'enregistrer le fichier", "No se pudo guardar el archivo")
    }
    static var cannotExport: String { t("Export failed", "書き出せませんでした", "导出失败", "내보내지 못했습니다", "Export fehlgeschlagen", "Échec de l'exportation", "No se pudo exportar") }
    static var emptyExport: String {
        t("There is nothing solid to write.", "書き出せる形がありません。", "没有可导出的实体形状。", "내보낼 입체가 없습니다.", "Es gibt keine Form zum Exportieren.", "Il n'y a aucune forme à exporter.", "No hay ninguna forma que exportar.")
    }
    static func format(_ f: ExportFormat) -> String {
        switch f {
        case .stl: return "STL — " + t("3D printing", "3Dプリント用", "3D 打印", "3D 프린트용", "3D-Druck", "impression 3D", "impresión 3D")
        case .threeMF: return "3MF — " + t("3D printing in colour", "色つき3Dプリント用", "彩色 3D 打印", "컬러 3D 프린트용", "3D-Druck in Farbe", "impression 3D en couleur", "impresión 3D en color")
        case .obj: return "OBJ — " + t("other 3D apps", "ほかの3Dソフト用", "其他 3D 软件", "다른 3D 앱용", "andere 3D-Programme", "autres logiciels 3D", "otros programas 3D")
        case .ply: return "PLY — " + t("with colours", "色つきデータ", "带颜色", "색상 포함", "mit Farben", "avec couleurs", "con colores")
        }
    }
    static var gapsTitle: String {
        t("The file was written, but its surface has gaps", "書き出しましたが、表面にすき間があります", "文件已导出，但表面有缝隙", "내보냈지만 표면에 틈이 있습니다",
          "Die Datei wurde geschrieben, aber die Oberfläche hat Lücken", "Fichier exporté, mais la surface présente des trous", "Se exportó, pero la superficie tiene huecos")
    }
    static var gapsInfo: String {
        t("It may not print well. Moving or thickening the thin parts usually helps.", "3Dプリントで失敗することがあります。細い部分を太くするか、少し動かすと直ることが多いです。", "3D 打印可能会失败。把细的部分加粗或稍微移动，通常就能解决。",
          "3D 프린트가 실패할 수 있습니다. 가는 부분을 굵게 하거나 조금 옮기면 대부분 해결됩니다.", "Der Druck könnte misslingen. Meist hilft es, dünne Teile dicker zu machen oder etwas zu verschieben.",
          "L'impression peut échouer. Épaissir ou déplacer légèrement les parties fines suffit en général.", "Puede fallar al imprimir. Suele bastar con engrosar o mover un poco las partes finas.")
    }
    static func wrote(_ file: String) -> String {
        t("Saved “\(file)”", "「\(file)」を書き出しました", "已导出“\(file)”", "‘\(file)’을(를) 내보냈습니다", "„\(file)“ gesichert", "« \(file) » enregistré", "«\(file)» guardado")
    }
    static var showInFinder: String { t("Show in Finder", "Finderで見る", "在访达中显示", "Finder에서 보기", "Im Finder zeigen", "Afficher dans le Finder", "Mostrar en el Finder") }
    static var exporting: String { t("Writing the file…", "書き出し中…", "正在导出…", "내보내는 중…", "Datei wird geschrieben …", "Exportation…", "Exportando…") }
    static var recoverTitle: String {
        t("Bring back your unsaved work?", "保存していない作業を戻しますか？", "要恢复未保存的内容吗？", "저장하지 않은 작업을 되살릴까요?", "Nicht gesicherte Arbeit wiederherstellen?", "Récupérer votre travail non enregistré ?", "¿Recuperar el trabajo sin guardar?")
    }
    static var recoverInfo: String {
        t("The app did not close properly last time.", "前回、アプリが正しく終了しませんでした。", "上次应用未正常退出。", "지난번에 앱이 정상적으로 종료되지 않았습니다.", "Die App wurde zuletzt nicht richtig beendet.", "L'app ne s'est pas fermée correctement la dernière fois.", "La app no se cerró bien la última vez.")
    }
    static var recover: String { t("Bring back", "戻す", "恢复", "되살리기", "Wiederherstellen", "Récupérer", "Recuperar") }
    static var discard: String { t("Throw away", "捨てる", "丢弃", "버리기", "Verwerfen", "Abandonner", "Descartar") }

    static var addShape: String { t("Add a shape", "形を足す", "添加形状", "모양 추가", "Form hinzufügen", "Ajouter une forme", "Añadir forma") }
    static var more: String { t("More", "もっと", "更多", "더 보기", "Mehr", "Plus", "Más") }
    static var less: String { t("Less", "閉じる", "收起", "접기", "Weniger", "Moins", "Menos") }
    static var shapes: String { t("Shapes", "形の一覧", "形状列表", "모양 목록", "Formen", "Formes", "Formas") }
    static var group: String { t("Group", "グループ", "组", "그룹", "Gruppe", "Groupe", "Grupo") }
    static var tileHelp: String {
        t("Click to add, or drag it into the view", "クリックで追加。ドラッグで好きな場所に置けます", "点击添加，或拖到画面中", "클릭하면 추가, 끌어서 원하는 곳에 놓기", "Klicken zum Hinzufügen oder in die Ansicht ziehen", "Cliquez pour ajouter ou glissez dans la vue", "Haz clic para añadir o arrástrala a la vista")
    }

    static var melt: String { t("Melt", "溶かす", "融化", "녹이기", "Schmelzen", "Fondre", "Fundir") }
    static var drip: String { t("Drip", "たれる", "滴落", "흘러내림", "Tropfen", "Couler", "Gotear") }
    static var smooth: String { t("Smooth", "なめらか", "平滑", "매끈하게", "Glatt", "Lisse", "Suave") }
    static var roundBlend: String { t("Round", "まるく", "圆润", "둥글게", "Rund", "Rond", "Redondo") }
    static var gooey: String { t("Gooey", "ねばねば", "黏稠", "끈적하게", "Zäh", "Gluant", "Pegajoso") }

    static var add: String { t("Add", "足す", "添加", "더하기", "Dazu", "Ajouter", "Añadir") }
    static var cut: String { t("Cut out", "くり抜く", "挖空", "파내기", "Ausstanzen", "Creuser", "Recortar") }
    static var color: String { t("Color", "色", "颜色", "색", "Farbe", "Couleur", "Color") }
    static var otherColor: String { t("Other colour", "ほかの色", "其他颜色", "다른 색", "Andere Farbe", "Autre couleur", "Otro color") }
    static var details: String { t("More settings", "くわしく", "更多设置", "자세히", "Mehr Einstellungen", "Plus de réglages", "Más ajustes") }
    static var gloss: String { t("Shine", "つや", "光泽", "광택", "Glanz", "Brillance", "Brillo") }
    static var meltThis: String { t("How far it melts", "溶け合う幅", "融合范围", "녹아드는 폭", "Schmelzweite", "Étendue de fusion", "Alcance de fusión") }
    static var roundEdges: String { t("Round edges", "角を丸く", "圆角", "모서리 둥글게", "Kanten runden", "Arrondir les bords", "Redondear bordes") }
    static var hollow: String { t("Hollow (wall)", "中を空にする", "掏空（壁厚）", "속 비우기", "Aushöhlen (Wand)", "Évider (paroi)", "Vaciar (pared)") }
    static var position: String { t("Position", "位置", "位置", "위치", "Position", "Position", "Posición") }
    static var turn: String { t("Turn", "回転", "旋转", "회전", "Drehung", "Rotation", "Giro") }
    static func selected(_ n: Int) -> String { t("\(n) shapes", "\(n)個の形", "\(n) 个形状", "모양 \(n)개", "\(n) Formen", "\(n) formes", "\(n) formas") }
    static var duplicate: String { t("Duplicate", "複製", "复制", "복제", "Duplizieren", "Dupliquer", "Duplicar") }
    static var mirror: String { t("Mirrored copy", "左右反対にコピー", "镜像复制", "좌우 반전 복제", "Gespiegelte Kopie", "Copie en miroir", "Copia reflejada") }
    static var copy: String { t("Copy", "コピー", "拷贝", "복사", "Kopieren", "Copier", "Copiar") }
    static var paste: String { t("Paste", "ペースト", "粘贴", "붙여넣기", "Einsetzen", "Coller", "Pegar") }
    static var takeOut: String { t("Cut", "カット", "剪切", "오려두기", "Ausschneiden", "Couper", "Cortar") }
    static var openRecent: String { t("Open Recent", "最近使った項目を開く", "打开最近使用", "최근 사용 열기", "Benutzte Dokumente", "Ouvrir l'élément récent", "Abrir recientes") }
    static var clearRecent: String { t("Clear Menu", "メニューを消去", "清除菜单", "메뉴 지우기", "Einträge löschen", "Effacer le menu", "Vaciar menú") }
    static var viewFrom: String { t("Look from…", "見る向き", "观察方向", "보는 방향", "Blickrichtung", "Point de vue", "Punto de vista") }
    static func side(_ s: Camera.Side) -> String {
        switch s {
        case .start: return t("As at the start", "はじめの向き", "初始方向", "처음 방향", "Wie am Anfang", "Comme au début", "Como al principio")
        case .front: return t("Front", "前", "前", "앞", "Vorn", "Devant", "Delante")
        case .back: return t("Back", "後ろ", "后", "뒤", "Hinten", "Derrière", "Detrás")
        case .right: return t("Right", "右", "右", "오른쪽", "Rechts", "Droite", "Derecha")
        case .left: return t("Left", "左", "左", "왼쪽", "Links", "Gauche", "Izquierda")
        case .top: return t("Top", "上", "上", "위", "Oben", "Dessus", "Arriba")
        }
    }
    static var delete: String { t("Delete", "削除", "删除", "삭제", "Löschen", "Supprimer", "Eliminar") }
    static var hide: String { t("Hide / Show", "隠す・表示", "隐藏 / 显示", "숨기기 / 보이기", "Aus-/Einblenden", "Masquer / Afficher", "Ocultar / Mostrar") }
    static var toFloor: String { t("Put on the floor", "床に置く", "放到地面", "바닥에 놓기", "Auf den Boden stellen", "Poser au sol", "Poner en el suelo") }
    static var frame: String { t("Look at it", "ここを見る", "查看所选", "여기 보기", "Ansehen", "Regarder ici", "Ver esto") }
    static var showAll: String { t("Show everything", "全体を見る", "查看全部", "전체 보기", "Alles zeigen", "Tout voir", "Ver todo") }
    static var zoomIn: String { t("Closer", "近づく", "放大", "가까이", "Näher", "Plus près", "Acercar") }
    static var zoomOut: String { t("Farther", "離れる", "缩小", "멀리", "Weiter weg", "Plus loin", "Alejar") }
    static var selectAll: String { t("Select All", "すべて選ぶ", "全选", "모두 선택", "Alles auswählen", "Tout sélectionner", "Seleccionar todo") }
    static var shapeMenu: String { t("Shape", "形", "形状", "모양", "Form", "Forme", "Forma") }

    static var all: String { t("All", "すべて", "全部", "전체", "Alle", "Tous", "Todos") }
    static var search: String { t("Search", "さがす", "搜索", "검색", "Suchen", "Rechercher", "Buscar") }
    static var clearSearch: String { t("Clear the search", "検索を消す", "清除搜索", "검색 지우기", "Suche löschen", "Effacer la recherche", "Borrar la búsqueda") }
    static var nothingFound: String { t("Nothing found.", "見つかりませんでした。", "未找到。", "찾을 수 없습니다.", "Nichts gefunden.", "Aucun résultat.", "Sin resultados.") }
    static var noLibrary: String {
        t("No ready-made models were found.", "見本が見つかりません。", "未找到模型。", "견본을 찾을 수 없습니다.", "Keine Vorlagen gefunden.", "Aucun modèle trouvé.", "No se encontraron modelos.")
    }

    static var hintEmpty: String {
        Device.touch ? t("Tap a shape, or drag it here.", "形をタップするか、ここへドラッグしてください。", "点按形状，或把它拖到这里。", "모양을 탭하거나 여기로 끌어오세요.",
                         "Auf eine Form tippen oder hierher ziehen.", "Touchez une forme ou glissez-la ici.", "Toca una forma o arrástrala aquí.") :
        t("Click a shape on the left, or drag it here.", "左の形をクリックするか、ここへドラッグしてください。", "点击左侧的形状，或把它拖到这里。", "왼쪽 모양을 클릭하거나 여기로 끌어오세요.",
          "Links auf eine Form klicken oder hierher ziehen.", "Cliquez sur une forme à gauche ou glissez-la ici.", "Haz clic en una forma de la izquierda o arrástrala aquí.")
    }
    static var several: String { t("Select several", "いくつも選ぶ", "选择多个", "여러 개 선택", "Mehrere auswählen", "Sélection multiple", "Seleccionar varias") }
    static var hintCut: String {
        t("This shape cuts a hole. Put it where it overlaps another one.", "この形が穴になります。ほかの形に重ねてください。", "此形状会挖出一个洞。请把它与其他形状重叠。", "이 모양이 구멍이 됩니다. 다른 모양에 겹쳐 놓으세요.",
          "Diese Form schneidet ein Loch. Schiebe sie in eine andere hinein.", "Cette forme creuse un trou. Superposez-la à une autre.", "Esta forma hace un agujero. Ponla sobre otra.")
    }

    // what the thing under the pointer does
    static var grabMove: String { t("Drag to move", "ドラッグで動かす", "拖动以移动", "끌어서 이동", "Ziehen zum Bewegen", "Glisser pour déplacer", "Arrastra para mover") }
    static func grabStretch(_ i: Int) -> String {
        i == 0 ? t("Wider or narrower", "横に伸ばす", "左右拉伸", "가로로 늘이기", "Breiter oder schmaler", "Élargir ou rétrécir", "Ensanchar o estrechar")
            : i == 1 ? t("Deeper or flatter", "奥に伸ばす", "前后拉伸", "세로로 늘이기", "Tiefer oder flacher", "Allonger en profondeur", "Alargar hacia el fondo")
            : t("Taller or shorter", "高さを変える", "改变高度", "높이 바꾸기", "Höher oder niedriger", "Changer la hauteur", "Cambiar la altura")
    }
    static func extent(_ i: Int) -> String { dimension(["Width", "Depth", "Height"][i]) }
    static var grabAxis: String { t("Move this way", "この向きに動かす", "沿此方向移动", "이 방향으로 이동", "In diese Richtung", "Déplacer dans ce sens", "Mover en esta dirección") }
    static var grabFloor: String { t("Slide on the floor", "床の上で動かす", "在地面上移动", "바닥에서 이동", "Auf dem Boden bewegen", "Glisser au sol", "Mover por el suelo") }
    static var grabPlane: String { t("Move in this plane", "この面の上で動かす", "在此平面内移动", "이 면에서 이동", "In dieser Ebene bewegen", "Déplacer dans ce plan", "Mover en este plano") }
    static var handles: String { t("Handles", "目印", "操作柄", "손잡이", "Griffe", "Poignées", "Tiradores") }
    static func tool(_ g: GizmoTool) -> String {
        switch g {
        case .select: return t("None, only select", "選ぶだけ", "仅选择", "선택만", "Keine, nur auswählen", "Aucune, sélection seule", "Ninguno, solo seleccionar")
        case .all: return t("All", "ぜんぶ", "全部", "전부", "Alle", "Toutes", "Todos")
        case .move: return t("Move", "動かす", "移动", "이동", "Bewegen", "Déplacer", "Mover")
        case .turn: return t("Turn", "回す", "旋转", "회전", "Drehen", "Tourner", "Girar")
        case .size: return t("Size", "大きさ", "大小", "크기", "Größe", "Taille", "Tamaño")
        }
    }
    static var grabHeight: String { t("Up and down", "上下に動かす", "上下移动", "위아래로 이동", "Hoch und runter", "Monter et descendre", "Subir y bajar") }
    static var grabTurn: String { t("Turn", "まわす", "旋转", "돌리기", "Drehen", "Tourner", "Girar") }
    static var grabSize: String { t("Bigger or smaller", "全体の大きさを変える", "整体缩放", "전체 크기 바꾸기", "Größer oder kleiner", "Agrandir ou réduire", "Cambiar tamaño") }

    private static var around: String { t("Look around", "まわりから見る", "环视", "둘러보기", "Umsehen", "Tourner autour", "Mirar alrededor") }
    private static var onePart: String { t("Take one part of a library model", "見本の部品を1つだけ選ぶ", "只选择模型的一个部件", "견본의 부품 하나만 선택", "Nur ein Teil einer Vorlage", "Une seule pièce d'un modèle", "Una sola pieza de un modelo") }
    private static var itsMenu: String { t("Menu for that shape", "その形のメニュー", "该形状的菜单", "모양 메뉴", "Menü der Form", "Menu de la forme", "Menú de la forma") }
    private static var onFloor: String { t("Move it on the floor", "床の上で動かす", "在地面上移动", "바닥에서 이동", "Auf dem Boden bewegen", "La déplacer au sol", "Moverla por el suelo") }
    private static var slideView: String { t("Slide the view", "視点をずらす", "平移视图", "시점 옮기기", "Ansicht verschieben", "Faire glisser la vue", "Desplazar la vista") }
    private static var zoom: String { t("Zoom", "拡大・縮小", "缩放", "확대 / 축소", "Zoomen", "Zoomer", "Zoom") }
    private static var handleRows: [(String, String)] {
        [(t("Straight arrow", "まっすぐな矢印", "直箭头", "곧은 화살표", "Gerader Pfeil", "Flèche droite", "Flecha recta"),
          t("Move that way only", "その向きにだけ動かす", "只沿该方向移动", "그 방향으로만 이동", "Nur in diese Richtung", "Déplacer dans ce sens", "Mover solo en esa dirección")),
         (t("Curved arrow", "曲がった矢印", "弯箭头", "굽은 화살표", "Gebogener Pfeil", "Flèche courbe", "Flecha curva"), grabTurn),
         (t("Small cube", "面の小さな四角", "面上的小方块", "면의 작은 네모", "Kleiner Würfel", "Petit cube", "Cubo pequeño"),
          t("Stretch that side", "その面を伸ばす", "拉伸该面", "그 면 늘이기", "Diese Seite strecken", "Étirer ce côté", "Estirar ese lado")),
         (t("White dot", "真ん中の白い丸", "中间的白点", "가운데 흰 점", "Weißer Punkt", "Point blanc", "Punto blanco"), grabSize)]
    }
    private static var view: String { t("View", "見る", "视图", "보기", "Ansicht", "Vue", "Vista") }
    /// What the hands can do, in three parts.
    static var gestures: [(title: String, rows: [(String, String)])] {
        [(shapeMenu, [
             (t("Click", "クリック", "单击", "클릭", "Klick", "Clic", "Clic"),
              t("Select a shape (Shift adds more)", "形を選ぶ（Shiftで追加）", "选择形状（Shift 多选）", "모양 선택 (Shift로 추가)", "Form auswählen (Umschalt: mehrere)", "Sélectionner (Maj : plusieurs)", "Seleccionar (Mayús: varias)")),
             (t("Double-click", "ダブルクリック", "双击", "더블 클릭", "Doppelklick", "Double-clic", "Doble clic"),
              onePart),
             (t("Right-click", "右クリック", "右键单击", "오른쪽 클릭", "Rechtsklick", "Clic droit", "Clic derecho"),
              itsMenu),
             (t("Drag a shape", "形をドラッグ", "拖动形状", "모양 끌기", "Form ziehen", "Glisser une forme", "Arrastrar una forma"),
              onFloor),
             (t("Shift + drag", "Shift＋ドラッグ", "Shift + 拖动", "Shift + 끌기", "Umschalt + Ziehen", "Maj + glisser", "Mayús + arrastrar"),
              t("Move up and down", "上下に動かす", "上下移动", "위아래로 이동", "Hoch und runter", "Monter et descendre", "Subir y bajar"))] + handleRows + [
             (t("Ctrl or ⌘ while dragging", "ドラッグ中にCtrlか⌘", "拖动时按 Ctrl 或 ⌘", "끌면서 Ctrl 또는 ⌘", "Ctrl oder ⌘ beim Ziehen", "Ctrl ou ⌘ en glissant", "Ctrl o ⌘ al arrastrar"),
              t("Steps of 1 mm, 15°, 5%", "1mm・15°・5%刻み", "步进 1 mm、15°、5%", "1mm·15°·5% 단위", "Schritte: 1 mm, 15°, 5 %", "Pas de 1 mm, 15°, 5 %", "Pasos de 1 mm, 15°, 5 %")),
             ("Q A W E R", t("Which handles are shown", "出す目印を選ぶ", "选择显示的操作柄", "보일 손잡이 고르기", "Welche Griffe erscheinen", "Poignées affichées", "Qué tiradores se ven"))]),
         (view, [
             (t("Two-finger scroll", "二本指でスクロール", "双指滚动", "두 손가락 스크롤", "Mit zwei Fingern scrollen", "Défiler à deux doigts", "Desplazar con dos dedos"), around),
             (t("Drag empty space", "何もない所をドラッグ", "拖动空白处", "빈 곳 끌기", "Leere Fläche ziehen", "Glisser dans le vide", "Arrastrar el vacío"),
              slideView),
             (t("Drag with the right button", "右ボタンでドラッグ", "按住右键拖动", "오른쪽 버튼으로 끌기", "Mit rechter Taste ziehen", "Glisser, bouton droit", "Arrastrar, botón derecho"), around),
             (t("Pinch, mouse wheel", "ピンチ・ホイール", "捏合、滚轮", "핀치, 휠", "Aufziehen, Mausrad", "Pincer, molette", "Pellizcar, rueda"),
              zoom),
             (t("Space + drag", "スペース＋ドラッグ", "空格 + 拖动", "스페이스 + 끌기", "Leertaste + Ziehen", "Espace + glisser", "Espacio + arrastrar"),
              t("Slide the view, also over a shape", "形の上でも視点をずらす", "在形状上也可平移视图", "모양 위에서도 시점 옮기기", "Ansicht verschieben, auch über Formen", "Glisser la vue, même sur une forme", "Desplazar la vista, también sobre formas")),
             ("1 3 7", t("Look from the front, the right, the top", "前・右・上から見る", "从前、右、上方观察", "앞·오른쪽·위에서 보기", "Von vorn, rechts, oben ansehen", "Voir de face, de droite, de dessus", "Ver de frente, derecha, arriba")),
             ("F", frame)]),
         (t("Keys", "キー", "按键", "키", "Tasten", "Touches", "Teclas"), [
             (t("Arrow keys", "矢印キー", "方向键", "방향키", "Pfeiltasten", "Flèches", "Flechas"),
              t("Nudge 1 mm (Shift 10 mm)", "1mm動かす（Shiftで10mm）", "移动 1 mm（Shift 10 mm）", "1mm 이동 (Shift 10mm)", "1 mm bewegen (Umschalt 10 mm)", "Déplacer de 1 mm (Maj : 10 mm)", "Mover 1 mm (Mayús: 10 mm)")),
             ("⌘C  ⌘V", copy + " / " + paste),
             ("⌘D", duplicate),
             ("⇧⌘D", mirror),
             ("⌘Z  ⇧⌘Z", undo + " / " + redo),
             ("Delete", delete)])]
    }
    /// The same for fingers.
    static var touches: [(title: String, rows: [(String, String)])] {
        [(shapeMenu, [
             (t("Tap", "タップ", "点按", "탭", "Tippen", "Toucher", "Tocar"), t("Select a shape", "形を選ぶ", "选择形状", "모양 선택", "Form auswählen", "Sélectionner", "Seleccionar")),
             (t("Double-tap", "ダブルタップ", "双击", "두 번 탭", "Doppeltippen", "Toucher deux fois", "Tocar dos veces"), onePart),
             (t("Touch and hold", "長押し", "长按", "길게 누르기", "Gedrückt halten", "Maintenir le doigt", "Mantener pulsado"), itsMenu),
             (t("Drag a shape", "形をドラッグ", "拖动形状", "모양 끌기", "Form ziehen", "Glisser une forme", "Arrastrar una forma"), onFloor)] + handleRows),
         (view, [
             (t("Two fingers", "二本指でなぞる", "双指拖动", "두 손가락으로 끌기", "Mit zwei Fingern ziehen", "Glisser à deux doigts", "Arrastrar con dos dedos"), around),
             (t("Pinch", "ピンチ", "捏合", "핀치", "Auf- und zuziehen", "Pincer", "Pellizcar"), zoom),
             (t("Drag empty space", "何もない所をドラッグ", "拖动空白处", "빈 곳 끌기", "Leere Fläche ziehen", "Glisser dans le vide", "Arrastrar el vacío"), slideView)])]
    }

    static func kind(_ k: Kind) -> String { kind(k, language) }
    private static let kinds: [Kind: [String]] = [
        // en, ja, zh, ko, de, fr, es
        .Sphere: ["Sphere", "球", "球体", "구", "Kugel", "Sphère", "Esfera"],
        .Box: ["Box", "箱", "立方体", "상자", "Würfel", "Boîte", "Caja"],
        .Cylinder: ["Cylinder", "円柱", "圆柱", "원기둥", "Zylinder", "Cylindre", "Cilindro"],
        .Torus: ["Ring", "輪", "圆环", "고리", "Ring", "Anneau", "Anillo"],
        .Cone: ["Cone", "円すい", "圆锥", "원뿔", "Kegel", "Cône", "Cono"],
        .Extrude: ["Extrude", "押し出し", "拉伸", "돌출", "Extrusion", "Extrusion", "Extrusión"],
        .Prism3: ["Prism", "三角柱", "三棱柱", "삼각기둥", "Prisma", "Prisme", "Prisma"],
        .PrismN: ["Polygon", "多角柱", "多棱柱", "다각기둥", "Vieleck", "Polygone", "Polígono"],
        .Octa: ["Octahedron", "8面体", "八面体", "팔면체", "Oktaeder", "Octaèdre", "Octaedro"],
        .Tetra: ["Tetrahedron", "4面体", "四面体", "사면체", "Tetraeder", "Tétraèdre", "Tetraedro"],
        .Pyramid: ["Pyramid", "ピラミッド", "金字塔", "피라미드", "Pyramide", "Pyramide", "Pirámide"],
        .Capsule: ["Capsule", "カプセル", "胶囊", "캡슐", "Kapsel", "Capsule", "Cápsula"],
        .Hemi: ["Dome", "半球", "半球", "반구", "Halbkugel", "Dôme", "Cúpula"],
        .Tube: ["Pipe", "パイプ", "管", "파이프", "Rohr", "Tuyau", "Tubo"],
        .Wedge: ["Wedge", "くさび", "楔形", "쐐기", "Keil", "Coin", "Cuña"],
        .Star: ["Star", "星", "星形", "별", "Stern", "Étoile", "Estrella"],
        .Revolve: ["Revolve", "ろくろ", "旋转体", "회전체", "Drehkörper", "Révolution", "Torneado"],
        .Loft: ["Loft", "ロフト", "放样", "로프트", "Loft", "Lissage", "Loft"],
        .Curve: ["String", "ひも", "曲线", "끈", "Schnur", "Cordon", "Cordón"],
        .Sweep: ["Sweep", "スイープ", "扫掠", "스윕", "Sweep", "Balayage", "Barrido"],
        .Mesh: ["Mesh", "メッシュ", "网格", "메시", "Netz", "Maillage", "Malla"],
    ]
    private static func kind(_ k: Kind, _ l: Language) -> String { kinds[k]?[Language.allCases.firstIndex(of: l)!] ?? k.label }
    /// The name of a shape. One it got by itself follows the language; one that was typed stays.
    static func shown(_ s: Shape) -> String { s.name == k(s) || (kinds[s.kind] ?? []).contains(s.name) ? kind(s.kind) : s.name }
    private static func k(_ s: Shape) -> String { s.kind.label }
    /// "Group 3" is what a numbered group is called in every file.
    static func number(_ g: Group) -> Substring? {
        guard g.name.hasPrefix("Group") else { return nil }
        let n = g.name.dropFirst(5)
        return n.allSatisfy { $0 == " " || $0.isNumber } ? n : nil
    }
    static func shown(_ g: Group) -> String { number(g).map { group + $0 } ?? g.name }

    /// Translates the size and parameter names that come from the model.
    static func dimension(_ name: String) -> String {
        guard let row = dimensions[name], let i = Language.allCases.firstIndex(of: language) else { return name }
        return i == 0 ? name : row[i - 1]
    }
    private static let dimensions: [String: [String]] = [
        "Radius": ["半径", "半径", "반지름", "Radius", "Rayon", "Radio"],
        "Width": ["横", "宽度", "너비", "Breite", "Largeur", "Ancho"],
        "Depth": ["奥行き", "深度", "깊이", "Tiefe", "Profondeur", "Fondo"],
        "Height": ["高さ", "高度", "높이", "Höhe", "Hauteur", "Alto"],
        "Major radius": ["輪の半径", "环半径", "고리 반지름", "Ringradius", "Rayon de l'anneau", "Radio del anillo"],
        "Minor radius": ["太さ", "粗细", "굵기", "Dicke", "Épaisseur", "Grosor"],
        "Outer radius": ["外の半径", "外半径", "바깥 반지름", "Außenradius", "Rayon extérieur", "Radio exterior"],
        "Base radius": ["底の半径", "底面半径", "밑면 반지름", "Grundradius", "Rayon de base", "Radio de la base"],
        "Length": ["長さ", "长度", "길이", "Länge", "Longueur", "Largo"],
        "Wall": ["厚み", "壁厚", "벽 두께", "Wand", "Paroi", "Pared"],
        "Sides": ["角の数", "边数", "변의 수", "Ecken", "Côtés", "Lados"],
        "Points": ["とがりの数", "角数", "꼭짓점 수", "Zacken", "Branches", "Puntas"],
        "Inner ratio": ["くぼみ", "凹陷", "안쪽 비율", "Einschnitt", "Creux", "Hendidura"],
        "Angle": ["角度", "角度", "각도", "Winkel", "Angle", "Ángulo"],
        "Closed": ["つなげる", "闭合", "닫기", "Geschlossen", "Fermé", "Cerrado"],
        "Smoothness": ["なめらかさ", "平滑度", "매끄러움", "Glätte", "Douceur", "Suavidad"],
        "Flat ends": ["端を平らに", "平端", "끝을 평평하게", "Flache Enden", "Extrémités plates", "Extremos planos"],
        "Thickness": ["太さ", "粗细", "굵기", "Dicke", "Épaisseur", "Grosor"],
    ]

    /// The library is written in Japanese; elsewhere its categories are translated and its models use their English tag.
    static func category(_ name: String) -> String {
        guard let row = categories[name], language != .ja, let i = Language.allCases.firstIndex(of: language) else { return name }
        return row[i == 0 ? 0 : i - 1]
    }
    private static let categories: [String: [String]] = [
        // en, zh, ko, de, fr, es
        "どうぶつ": ["Animals", "动物", "동물", "Tiere", "Animaux", "Animales"],
        "たてもの": ["Buildings", "建筑", "건물", "Gebäude", "Bâtiments", "Edificios"],
        "たべもの": ["Food", "食物", "음식", "Essen", "Nourriture", "Comida"],
        "かぐ": ["Furniture", "家具", "가구", "Möbel", "Meubles", "Muebles"],
        "て": ["Hands", "手", "손", "Hände", "Mains", "Manos"],
        "しぜん": ["Nature", "自然", "자연", "Natur", "Nature", "Naturaleza"],
        "ひと": ["People", "人物", "사람", "Menschen", "Personnes", "Personas"],
        "プリントインプレース": ["Print in place", "一体打印", "일체형 출력", "Fertig gedruckt", "Imprimé assemblé", "Impreso montado"],
        "3Dプリント": ["Print tests", "打印测试", "출력 테스트", "Drucktests", "Tests d'impression", "Pruebas"],
        "リアルなひと": ["Realistic people", "写实人物", "사실적인 사람", "Echte Menschen", "Personnes réalistes", "Gente realista"],
        "どうぐ": ["Tools", "工具", "도구", "Werkzeug", "Outils", "Herramientas"],
        "くらしのもの": ["Everyday things", "日用品", "생활용품", "Alltag", "Quotidien", "Cotidiano"],
        "デフォルメ": ["Toon", "卡通", "캐릭터", "Comic", "Dessin animé", "Caricatura"],
        "まち": ["Town", "城镇", "마을", "Stadt", "Ville", "Ciudad"],
        "のりもの": ["Vehicles", "交通工具", "탈것", "Fahrzeuge", "Véhicules", "Vehículos"],
    ]

    // MARK: the tutorial

    static var tourWelcome: String { t("Welcome to Melt 3D", "Melt 3D へようこそ", "欢迎使用 Melt 3D", "Melt 3D에 오신 것을 환영합니다", "Willkommen bei Melt 3D", "Bienvenue dans Melt 3D", "Te damos la bienvenida a Melt 3D") }
    static var tourWelcomeText: String {
        t("Put simple shapes together, melt them into one, and make something of your own. Try it once with your own hands: it takes about a minute.",
          "かんたんな形を置いて、溶かしてくっつけると、\n自分だけの形ができます。\nまずは1分、実際にさわって試してみましょう。",
          "把简单的形状放在一起，让它们融成一体，做出属于自己的造型。先花一分钟亲手试试吧。",
          "간단한 모양을 놓고 녹여 붙이면 나만의 모양이 됩니다. 먼저 1분만 직접 만져 보세요.",
          "Stelle einfache Formen zusammen, verschmilz sie und mach etwas Eigenes daraus. Probier es selbst aus: Es dauert etwa eine Minute.",
          "Assemblez des formes simples, faites-les fondre et créez la vôtre. Essayez par vous-même : une minute suffit.",
          "Junta formas sencillas, fúndelas y crea algo tuyo. Pruébalo con tus manos: tarda un minuto.")
    }
    static var tourStart: String { t("Try it", "やってみる", "开始体验", "해 보기", "Ausprobieren", "Essayer", "Probar") }
    static var tourSkip: String { t("Skip", "スキップ", "跳过", "건너뛰기", "Überspringen", "Passer", "Omitir") }
    static var tourEnd: String { t("End tutorial", "チュートリアルを終える", "结束教程", "튜토리얼 끝내기", "Einführung beenden", "Quitter le tutoriel", "Terminar tutorial") }
    static var tourNext: String { t("Next", "次へ", "下一步", "다음", "Weiter", "Suivant", "Siguiente") }
    static var tourBack: String { t("Back", "戻る", "上一步", "뒤로", "Zurück", "Retour", "Atrás") }
    static var tourAdd: String { t("Add a shape", "形を足す", "添加形状", "모양 추가하기", "Form hinzufügen", "Ajoutez une forme", "Añade una forma") }
    static var tourAddText: String {
        Device.touch ? t("Tap the sphere.", "「球」をタップします。", "点按“球体”。", "‘구’를 탭하세요.", "Tippe auf die Kugel.", "Touchez la sphère.", "Toca la esfera.") :
        t("Click the sphere on the left.", "左の「球」をクリックします。", "点击左侧的“球体”。", "왼쪽의 ‘구’를 클릭하세요.", "Klicke links auf die Kugel.", "Cliquez sur la sphère à gauche.", "Haz clic en la esfera de la izquierda.")
    }
    static var tourMove: String { t("Move it", "動かす", "移动它", "움직이기", "Bewegen", "Déplacez-la", "Muévela") }
    static var tourMoveText: String {
        t("Pull a straight arrow, or the sphere itself. Near the box, the two stick together.", "まっすぐな矢印か、球そのものを引っぱります。\n箱に近づけると、くっつきます。", "拖动直箭头，或直接拖动球体。靠近方块时，两者会粘在一起。", "곧은 화살표나 구 자체를 끌어 보세요. 상자에 가까이 가면 붙습니다.",
          "Zieh an einem geraden Pfeil oder an der Kugel selbst. Nahe am Würfel kleben beide zusammen.", "Tirez une flèche droite, ou la sphère elle-même. Près de la boîte, elles se collent.", "Tira de una flecha recta o de la propia esfera. Cerca de la caja se pegan.")
    }
    static var tourMelt: String { t("Melt them", "溶かす", "让它们融化", "녹이기", "Verschmelzen", "Faites-les fondre", "Fúndelas") }
    static var tourMeltText: String { t("Pull this knob to the right.", "このつまみを右へ動かします。", "把这个滑块向右拖。", "이 손잡이를 오른쪽으로 끄세요.", "Zieh diesen Regler nach rechts.", "Tirez ce curseur vers la droite.", "Arrastra este control a la derecha.") }
    static var tourLook: String { t("Look around", "まわりから見る", "环视一圈", "둘러보기", "Umsehen", "Tournez autour", "Mira alrededor") }
    static var tourLookText: String {
        Device.touch ? t("Drag with two fingers to turn the view.", "二本指でなぞると、向きが変わります。", "用双指拖动来转动视角。", "두 손가락으로 끌면 방향이 바뀝니다.",
                         "Zieh mit zwei Fingern, um die Ansicht zu drehen.", "Glissez avec deux doigts pour tourner la vue.", "Arrastra con dos dedos para girar la vista.") :
        t("Scroll with two fingers to turn the view. With a mouse, drag with the right button.", "二本指でスクロールすると、向きが変わります。\nマウスなら、右ボタンでドラッグします。", "用双指滚动来转动视角。使用鼠标时，按住右键拖动。", "두 손가락으로 스크롤하면 방향이 바뀝니다. 마우스는 오른쪽 버튼으로 끄세요.",
          "Scrolle mit zwei Fingern, um die Ansicht zu drehen. Mit der Maus: mit der rechten Taste ziehen.", "Faites défiler à deux doigts pour tourner la vue. À la souris : glissez avec le bouton droit.", "Desplaza con dos dedos para girar la vista. Con ratón: arrastra con el botón derecho.")
    }
    static var tourSave: String { t("Take it out", "書き出す", "导出作品", "내보내기", "Mitnehmen", "Exportez", "Llévatela") }
    static var tourSaveText: String {
        t("When you like it, Export writes a file for a 3D printer. Undo takes back any mistake.", "気に入ったら「書き出し」で、\n3Dプリント用のファイルにできます。\n失敗しても「元に戻す」で戻せます。", "满意后，用“导出”生成 3D 打印文件。出错时可以“撤销”。",
          "마음에 들면 ‘내보내기’로 3D 프린트용 파일을 만드세요. 실수해도 ‘실행 취소’로 되돌릴 수 있습니다.", "Gefällt es dir, schreibt „Exportieren“ eine Datei für den 3D-Drucker. „Widerrufen“ macht jeden Fehler rückgängig.",
          "Quand elle vous plaît, « Exporter » crée un fichier pour imprimante 3D. « Annuler » corrige toute erreur.", "Cuando te guste, «Exportar» crea un archivo para impresora 3D. «Deshacer» corrige cualquier error.")
    }
    static var tourKeep: String { t("Keep going with this", "このまま続ける", "继续编辑", "이어서 만들기", "Damit weitermachen", "Continuer avec", "Seguir con esto") }
    static var tourMine: String { t("Back to my work", "自分の作品に戻る", "回到我的作品", "내 작품으로 돌아가기", "Zurück zu meiner Arbeit", "Revenir à mon travail", "Volver a mi trabajo") }
    static var tourLibrary: String { t("Start from a model", "見本から始める", "从模型开始", "견본으로 시작", "Mit einer Vorlage starten", "Partir d'un modèle", "Empezar con un modelo") }
    static var tourDone: String { t("Well done!", "できました！", "做得好！", "잘했어요!", "Geschafft!", "Bravo !", "¡Muy bien!") }
}
