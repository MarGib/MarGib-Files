using System;

namespace MarGibFiles.Services;

/// <summary>
/// Full UI translations for Menu, Sidebar, Help, Updates & About across all 10 supported
/// languages (EN, PL, DE, FR, IT, ES, NL, PT, CS, UK), matching the macOS edition.
/// </summary>
public static class UiStrings
{
    public static string Pick(
        string en, string pl, string de, string fr, string it, string es,
        string? nl = null, string? pt = null, string? cs = null, string? uk = null)
    {
        return LocalizationService.CurrentCode switch
        {
            "pl" => pl,
            "de" => de,
            "fr" => fr,
            "it" => it,
            "es" => es,
            "nl" => nl ?? en,
            "pt" => pt ?? en,
            "cs" => cs ?? en,
            "uk" => uk ?? en,
            _ => en
        };
    }

    public static string NewFile => Pick("New file", "Nowy plik", "Neue Datei", "Nouveau fichier", "Nuovo file", "Nuevo archivo", "Nieuw bestand", "Novo ficheiro", "Nový soubor", "Новий файл");
    public static string NewFolder => Pick("New folder", "Nowy folder", "Neuer Ordner", "Nouveau dossier", "Nuova cartella", "Nueva carpeta", "Nieuwe map", "Nova pasta", "Nová složka", "Нова папка");
    public static string Rename => Pick("Rename", "Zmień nazwę", "Umbenennen", "Renommer", "Rinomina", "Cambiar nombre", "Naam wijzigen", "Mudar o nome", "Přejmenovat", "Перейменувати");
    public static string Delete => Pick("Delete", "Usuń", "Löschen", "Supprimer", "Elimina", "Eliminar", "Verwijderen", "Eliminar", "Smazat", "Видалити");
    public static string NameLabel => Pick("Name:", "Nazwa:", "Name:", "Nom :", "Nome:", "Nombre:", "Naam:", "Nome:", "Název:", "Назва:");

    // ── Top Menu Headers ──
    public static string MenuFile => Pick("_File", "_Plik", "_Datei", "_Fichier", "_File", "_Archivo", "_Bestand", "_Ficheiro", "_Soubor", "_Файл");
    public static string MenuEdit => Pick("_Edit", "_Edycja", "_Bearbeiten", "_Édition", "_Modifica", "_Editar", "_Bewerken", "_Editar", "_Úpravy", "_Правка");
    public static string MenuCmd => Pick("_Commands", "P_olecenia", "_Befehle", "_Commandes", "_Comandi", "_Comandos", "_Opdrachten", "_Comandos", "_Příkazy", "_Команди");
    public static string MenuView => Pick("_View", "_Widok", "_Ansicht", "_Affichage", "_Visualizza", "_Ver", "_Beeld", "_Ver", "_Zobrazení", "_Вигляд");
    public static string MenuNet => Pick("_Network", "_Sieć", "_Netzwerk", "_Réseau", "_Rete", "_Red", "_Netwerk", "_Rede", "_Síť", "_Мережа");
    public static string MenuOpt => Pick("_Options", "_Konfiguracja", "_Einstellungen", "_Options", "_Opzioni", "_Opciones", "_Opties", "_Opções", "_Možnosti", "_Параметри");
    public static string MenuHelp => Pick("_Help", "P_omoc", "_Hilfe", "_Aide", "_Aiuto", "A_yuda", "_Help", "_Ajuda", "_Nápověda", "_Довідка");

    // ── Top Menu Key Items ──
    public static string Undo => Pick("Undo", "Cofnij", "Rückgängig", "Annuler", "Annulla", "Deshacer", "Ongedaan maken", "Desfazer", "Zpět", "Скасувати");
    public static string Redo => Pick("Redo", "Ponów", "Wiederholen", "Rétablir", "Ripeti", "Rehacer", "Opnieuw", "Refazer", "Znovu", "Повторити");
    public static string FlatView => Pick(
        "Flat view (all files in subfolders)",
        "Wszystkie pliki z podfolderów (Widok płaski)",
        "Flache Ansicht (alle Dateien in Unterordnern)",
        "Vue à plat (tous les fichiers des sous-dossiers)",
        "Vista piatta (tutti i file nelle sottocartelle)",
        "Vista plana (todos los archivos en subcarpetas)",
        "Platte weergave (alle bestanden in submappen)",
        "Vista plana (todos os ficheiros em subpastas)",
        "Ploché zobrazení (všechny soubory v podsložkách)",
        "Плаский вигляд (усі файли в підтеках)");
    public static string Sidebar => Pick(
        "Sidebar (Places / Drives)",
        "Pasek boczny (Miejsca / Dyski)",
        "Seitenleiste (Orte / Laufwerke)",
        "Barre latérale (Emplacements / Disques)",
        "Barra laterale (Posizioni / Dischi)",
        "Barra lateral (Lugares / Unidades)",
        "Zijbalk (Locaties / Schijven)",
        "Barra lateral (Locais / Unidades)",
        "Boční panel (Místa / Disky)",
        "Бічна панель (Місця / Диски)");
    public static string PreviewPane => Pick("Live preview pane", "Boczny podgląd na żywo", "Vorschauleiste", "Volet d’aperçu", "Riquadro di anteprima", "Panel de vista previa", "Voorbeeldvenster", "Painel de pré-visualização", "Panel náhledu", "Панель попереднього перегляду");
    public static string HiddenFiles => Pick("Show hidden files", "Pokaż pliki ukryte", "Versteckte Dateien anzeigen", "Afficher les fichiers cachés", "Mostra file nascosti", "Mostrar archivos ocultos", "Verborgen bestanden tonen", "Mostrar ficheiros ocultos", "Zobrazit skryté soubory", "Показати приховані файли");
    public static string ToggleTheme => Pick("Toggle Dark / Light theme", "Przełącz motyw Dark / Light", "Dunkel / Hell umschalten", "Basculer sombre / clair", "Cambia tema scuro / chiaro", "Cambiar tema oscuro / claro", "Donker / licht thema", "Alternar tema escuro / claro", "Přepnout tmavý / světlý motiv", "Перемкнути темну / світлу тему");
    public static string Refresh => Pick("Refresh active panel", "Odśwież aktywny panel", "Aktives Panel aktualisieren", "Actualiser le panneau actif", "Aggiorna pannello attivo", "Actualizar panel activo", "Actief paneel vernieuwen", "Atualizar painel ativo", "Obnovit aktivní panel", "Оновити активну панель");
    public static string SwitchPanel => Pick("Switch panel", "Przełącz panel", "Panel wechseln", "Changer de panneau", "Cambia pannello", "Cambiar panel", "Paneel wisselen", "Alternar painel", "Přepnout panel", "Перемкнути панель");
    public static string PhotoImport => Pick(
        "Import photos from phone / SD...",
        "Import zdjęć z telefonu / karty SD...",
        "Fotos von Telefon / SD importieren...",
        "Importer des photos (téléphone / SD)...",
        "Importa foto da telefono / SD...",
        "Importar fotos de teléfono / SD...",
        "Foto’s importeren (telefoon / SD)...",
        "Importar fotos (telemóvel / SD)...",
        "Import fotek z telefonu / SD...",
        "Імпорт фото з телефону / SD...");
    public static string FullGuide => Pick("Full user guide...", "Pełna instrukcja obsługi...", "Vollständige Anleitung...", "Guide d’utilisation complet...", "Guida completa...", "Guía completa de uso...", "Volledige handleiding...", "Guia completo...", "Úplná příručka...", "Повний посібник...");
    public static string Shortcuts => Pick("Keyboard shortcuts...", "Skróty klawiaturowe...", "Tastenkürzel...", "Raccourcis clavier...", "Scorciatoie da tastiera...", "Atajos de teclado...", "Sneltoetsen...", "Atalhos de teclado...", "Klávesové zkratky...", "Гарячі клавіші...");
    public static string CheckUpdates => Pick("Check for updates...", "Sprawdź aktualizacje...", "Nach Updates suchen...", "Vérifier les mises à jour...", "Controlla aggiornamenti...", "Buscar actualizaciones...", "Controleren op updates...", "Procurar atualizações...", "Zkontrolovat aktualizace...", "Перевірити оновлення...");
    public static string About => Pick("About MarGib Files...", "O programie MarGib Files...", "Über MarGib Files...", "À propos de MarGib Files...", "Informazioni su MarGib Files...", "Acerca de MarGib Files...", "Over MarGib Files...", "Sobre o MarGib Files...", "O programu MarGib Files...", "Про MarGib Files...");

    // ── Sidebar ──
    public static string SbPlaces => Pick("Places", "Miejsca", "Orte", "Emplacements", "Posizioni", "Lugares", "Locaties", "Locais", "Místa", "Місця");
    public static string SbCloud => Pick("Cloud", "Chmura", "Cloud", "Nuage", "Cloud", "Nube", "Cloud", "Nuvem", "Cloud", "Хмара");
    public static string SbDrives => Pick("Drives", "Dyski", "Laufwerke", "Disques", "Dischi", "Unidades", "Schijven", "Unidades", "Disky", "Диски");
    public static string SbTools => Pick("Tools", "Narzędzia", "Werkzeuge", "Outils", "Strumenti", "Herramientas", "Hulpmiddelen", "Ferramentas", "Nástroje", "Інструменти");
    public static string Desktop => Pick("Desktop", "Pulpit", "Schreibtisch", "Bureau", "Scrivania", "Escritorio", "Bureaublad", "Ambiente de trabalho", "Plocha", "Робочий стіл");
    public static string Downloads => Pick("Downloads", "Pobrane", "Downloads", "Téléchargements", "Download", "Descargas", "Downloads", "Transferências", "Stažené", "Завантаження");
    public static string Documents => Pick("Documents", "Dokumenty", "Dokumente", "Documents", "Documenti", "Documentos", "Documenten", "Documentos", "Dokumenty", "Документи");
    public static string Pictures => Pick("Pictures", "Obrazy", "Bilder", "Images", "Immagini", "Imágenes", "Afbeeldingen", "Imagens", "Obrázky", "Зображення");
    public static string Music => Pick("Music", "Muzyka", "Musik", "Musique", "Musica", "Música", "Muziek", "Música", "Hudba", "Музика");
    public static string Videos => Pick("Videos", "Wideo", "Videos", "Vidéos", "Video", "Vídeos", "Video’s", "Vídeos", "Videa", "Відео");
    public static string Home => Pick("Home", "Dom", "Benutzer", "Accueil", "Home", "Inicio", "Persoonlijk", "Início", "Domů", "Домашня");
    public static string Free => Pick("free", "wolne", "frei", "libres", "liberi", "libres", "vrij", "livres", "volné", "вільно");
    public static string SbPhotoImport => Pick("Photo Import", "Import zdjęć", "Fotoimport", "Import photo", "Importa foto", "Importar fotos", "Foto-import", "Importar fotos", "Import fotek", "Імпорт фото");
    public static string SbTip => Pick(
        "Click: active panel • Alt+click: opposite panel",
        "Kliknij: aktywny panel • Alt+klik: drugi panel",
        "Klick: aktives Panel • Alt+Klick: anderes Panel",
        "Clic : panneau actif • Alt+clic : autre panneau",
        "Clic: pannello attivo • Alt+clic: altro pannello",
        "Clic: panel activo • Alt+clic: otro panel",
        "Klik: actief paneel • Alt+klik: ander paneel",
        "Clique: painel ativo • Alt+clique: outro painel",
        "Klik: aktivní panel • Alt+klik: druhý panel",
        "Клік: активна панель • Alt+клік: інша панель");
    public static string EjectTip => Pick("Safely eject", "Bezpiecznie wysuń", "Sicher auswerfen", "Éjecter en toute sécurité", "Espelli in sicurezza", "Expulsar con seguridad", "Veilig uitwerpen", "Ejetar com segurança", "Bezpečně vysunout", "Безпечно вийняти");

    // ── Common Buttons ──
    public static string Close => Pick("Close", "Zamknij", "Schließen", "Fermer", "Chiudi", "Cerrar", "Sluiten", "Fechar", "Zavřít", "Закрити");
    public static string DocsOnline => Pick("🌐 Full Docs on GitHub", "🌐 Pełna dokumentacja online", "🌐 Doku auf GitHub", "🌐 Doc complète sur GitHub", "🌐 Documentazione su GitHub", "🌐 Docs en GitHub", "🌐 Docs op GitHub", "🌐 Docs no GitHub", "🌐 Dokumentace na GitHubu", "🌐 Документація на GitHub");
    public static string HelpTitle => Pick("MarGib Files Help", "Pomoc — MarGib Files", "MarGib Files Hilfe", "Aide MarGib Files", "Aiuto MarGib Files", "Ayuda de MarGib Files", "MarGib Files Help", "Ajuda do MarGib Files", "Nápověda MarGib Files", "Довідка MarGib Files");
    public static string SearchHelpTip => Pick("Search help topics & shortcuts", "Szukaj w tematach i skrótach", "Hilfe durchsuchen", "Rechercher dans l’aide", "Cerca nella guida", "Buscar en la ayuda", "Zoek in help", "Pesquisar na ajuda", "Hledat v nápovědě", "Пошук у довідці");
    public static string CheckUpdatesBtn => Pick("⬆ Check for Updates", "⬆ Sprawdź aktualizacje", "⬆ Nach Updates suchen", "⬆ Vérifier les mises à jour", "⬆ Controlla aggiornamenti", "⬆ Buscar actualizaciones", "⬆ Controleren op updates", "⬆ Procurar atualizações", "⬆ Zkontrolovat aktualizace", "⬆ Перевірити оновлення");
    public static string SiteManager => Pick("FTP / FTPS / SFTP Site Manager...", "Menedżer serwerów FTP / FTPS / SFTP...", "Server-Manager (FTP / FTPS / SFTP)...", "Gestionnaire de sites FTP / FTPS / SFTP...", "Gestore siti FTP / FTPS / SFTP...", "Gestor de sitios FTP / FTPS / SFTP...", "Sitebeheer FTP / FTPS / SFTP...", "Gestor de sites FTP / FTPS / SFTP...", "Správce serverů FTP / FTPS / SFTP...", "Менеджер серверів FTP / FTPS / SFTP...");
    public static string ConnectSmb => Pick("Connect SMB / LAN Share (\\\\server\\share)...", "Połącz z udziałem SMB / NAS (\\\\server\\share)...", "SMB / NAS-Freigabe verbinden...", "Connecter un partage SMB / NAS...", "Connetti condivisione SMB / NAS...", "Conectar recurso SMB / NAS...", "SMB / NAS-share verbinden...", "Ligar partilha SMB / NAS...", "Připojit sdílení SMB / NAS...", "Підключити ресурс SMB / NAS...");
    public static string Setup => Pick("Setup / Configuration...", "Ustawienia / Konfiguracja...", "Einstellungen / Konfiguration...", "Paramètres / Configuration...", "Impostazioni / Configurazione...", "Ajustes / Configuración...", "Instellingen / Configuratie...", "Definições / Configuração...", "Nastavení / Konfigurace...", "Налаштування / Конфігурація...");
    public static string Themes => Pick("Theme Presets (Dark Ocean / Dracula / Solarized)...", "Motywy (Dark Ocean / Dracula / Solarized)...", "Farbthemen (Dark Ocean / Dracula / Solarized)...", "Thèmes (Dark Ocean / Dracula / Solarized)...", "Temi (Dark Ocean / Dracula / Solarized)...", "Temas (Dark Ocean / Dracula / Solarized)...", "Thema’s (Dark Ocean / Dracula / Solarized)...", "Temas (Dark Ocean / Dracula / Solarized)...", "Motivy (Dark Ocean / Dracula / Solarized)...", "Теми (Dark Ocean / Dracula / Solarized)...");
    public static string StripDiacritics => Pick("Remove diacritics (ą→a, ć→c, ę→e…)", "Usuń polskie znaki (ą→a, ć→c, ę→e…)", "Umlaute / Akzente entfernen", "Supprimer les accents", "Rimuovi accenti", "Quitar tildes", "Accenten verwijderen", "Remover acentos", "Odstranit diakritiku", "Прибрати діакритику");
    public static string ToolbarIconsMenu => Pick("Toolbar icons", "Ikony paska narzędzi", "Symbolleisten-Symbole", "Icônes de la barre", "Icone della barra", "Iconos de la barra", "Werkbalkpictogrammen", "Ícones da barra", "Ikony panelu nástrojů", "Іконки панелі інструментів");
    public static string IconsColor => Pick("Color-coded", "Kolorowe", "Farbig", "En couleur", "A colori", "En color", "Gekleurd", "Coloridos", "Barevné", "Кольорові");
    public static string IconsAccent => Pick("Theme accent", "Kolor motywu", "Akzentfarbe", "Couleur du thème", "Colore del tema", "Color del tema", "Themakleur", "Cor do tema", "Barva motivu", "Колір теми");
    public static string IconsMono => Pick("Monochrome", "Monochromatyczne", "Einfarbig", "Monochrome", "Monocromatiche", "Monocromáticos", "Monochroom", "Monocromáticos", "Jednobarevné", "Монохромні");
}
