#import "NCLocalization.h"

static NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, NSString *> *> *table;
static NSMutableArray<NSString *> *codes;
static NSString *current;
static BOOL polish;

NSString *L(NSString *en, NSString *pl) { return polish ? pl : en; }
NSString *T(NSString *key) { return table[current][key] ?: table[@"en"][key] ?: key; }

@implementation NCLanguage

+ (void)initialize {
    if (self != NCLanguage.class) return;
    NSArray *keys = @[@"F2", @"F3", @"F4", @"F5", @"F6", @"F7", @"F8", @"Space", @"ColName", @"ColExt", @"ColSize", @"ColMod", @"ColAttr", @"AuthorPrefix"];
    // One line per language, in the order of `keys`; an empty field falls back to English.
    NSDictionary<NSString *, NSString *> *rows = @{
        @"en": @"Rename|View|Edit|Copy|Move|New Folder|Delete|Quick Look|Name|Ext|Size|Modified|Attr|Author",
        @"pl": @"Zmień nazwę|Podgląd|Edytuj|Kopiuj|Przenieś|Nowy folder|Usuń|Quick Look|Nazwa|Rozsz.|Rozmiar|Zmodyfikowano|Atr.|Autor",
        @"de": @"Umbenennen|Ansehen|Bearbeiten|Kopieren|Verschieben|Neuer Ordner|Löschen|Übersicht|Name|Typ|Größe|Geändert|Attr.|Autor",
        @"fr": @"Renommer|Afficher|Éditer|Copier|Déplacer|Nouveau dossier|Supprimer|Coup d’œil|Nom|Ext.|Taille|Modifié|Attr.|Auteur",
        @"it": @"Rinomina|Visualizza|Modifica|Copia|Sposta|Nuova cartella|Elimina|Vista rapida|Nome|Est.|Dimensione|Modificato|Attr.|Autore",
        @"es": @"Renombrar|Ver|Editar|Copiar|Mover|Nueva carpeta|Eliminar|Vista rápida|Nombre|Ext.|Tamaño|Modificado|Atr.|Autor",
        @"nl": @"Hernoemen|Bekijken|Bewerken|Kopiëren|Verplaatsen|Nieuwe map|Verwijderen|Snelle weergave|Naam|Ext.|Grootte|Gewijzigd|Attr.|Auteur",
        @"pt": @"Renomear|Ver|Editar|Copiar|Mover|Nova pasta|Excluir|Visualização|Nome|Ext.|Tamanho|Modificado|Atr.|Autor",
        @"cs": @"Přejmenovat|Zobrazit|Upravit|Kopírovat|Přesunout|Nová složka|Smazat|Rychlý náhled|Název|Příp.|Velikost|Změněno|Atr.|Autor",
        @"uk": @"Перейменувати|Перегляд|Редагувати|Копіювати|Перемістити|Нова папка|Видалити|Швидкий перегляд|Назва|Розш.|Розмір|Змінено|Атр.|Автор",
    };
    codes = [@[@"en", @"pl", @"de", @"fr", @"it", @"es", @"nl", @"pt", @"cs", @"uk"] mutableCopy];
    table = [NSMutableDictionary dictionary];
    [rows enumerateKeysAndObjectsUsingBlock:^(NSString *code, NSString *row, BOOL *stop) {
        table[code] = [NSMutableDictionary dictionaryWithObjects:[row componentsSeparatedByString:@"|"] forKeys:keys];
    }];
    [self loadCustomFiles];
    NSString *saved = [NSUserDefaults.standardUserDefaults stringForKey:@"language"];
    NSString *system = [NSLocale.preferredLanguages.firstObject componentsSeparatedByString:@"-"].firstObject;
    current = [codes containsObject:saved ?: @""] ? saved : [codes containsObject:system ?: @""] ? system : @"en";
    polish = [current isEqualToString:@"pl"];
}

+ (NSArray<NSString *> *)codes { return codes; }
+ (NSString *)current { return current; }

+ (void)setCurrent:(NSString *)code {
    if (![codes containsObject:code]) return;
    current = [code copy];
    polish = [code isEqualToString:@"pl"];
    [NSUserDefaults.standardUserDefaults setObject:code forKey:@"language"];
}

+ (NSString *)nameOf:(NSString *)code {
    NSString *name = table[code][@"# Name"] ?: [[NSLocale localeWithLocaleIdentifier:code] localizedStringForLanguageCode:code];
    return name.length ? [[name substringToIndex:1].localizedUppercaseString stringByAppendingString:[name substringFromIndex:1]] : code.uppercaseString;
}

+ (void)loadCustomFiles {
    NSString *support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    NSString *folder = [support stringByAppendingPathComponent:@"MarGibFiles/lang"];
    NSCharacterSet *space = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    for (NSString *file in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil]) {
        if (![file.pathExtension isEqualToString:@"lang"]) continue;
        NSString *text = [NSString stringWithContentsOfFile:[folder stringByAppendingPathComponent:file] encoding:NSUTF8StringEncoding error:nil];
        NSString *code = file.stringByDeletingPathExtension.lowercaseString;
        if (!text || !code.length) continue;
        NSMutableDictionary *entries = table[code] ?: (table[code] = [NSMutableDictionary dictionary]);
        for (NSString *raw in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
            NSString *line = [raw stringByTrimmingCharactersInSet:space];
            BOOL name = [line hasPrefix:@"# Name:"];
            NSRange split = [line rangeOfString:name ? @":" : @"="];
            if (split.location == NSNotFound || (!name && [line hasPrefix:@"#"])) continue;
            NSString *key = [[line substringToIndex:split.location] stringByTrimmingCharactersInSet:space];
            entries[key] = [[line substringFromIndex:NSMaxRange(split)] stringByTrimmingCharactersInSet:space];
        }
        if (![codes containsObject:code]) [codes addObject:code];
    }
}
@end
