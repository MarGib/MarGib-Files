using System;
using System.Collections.Generic;

namespace MarGibFiles.Services;

/// <summary>
/// Full UI translations for Menu, Sidebar, Help & About across 6 languages
/// (EN, PL, DE, FR, IT, ES), matching the macOS edition.
/// Other languages (NL, PT, CS, UK) cleanly fall back to English (or external .lang files).
/// </summary>
public static class UiStrings
{
    public static string Pick(string en, string pl, string de, string fr, string it, string es)
    {
        return LocalizationService.CurrentCode switch
        {
            "pl" => pl,
            "de" => de,
            "fr" => fr,
            "it" => it,
            "es" => es,
            _ => en
        };
    }

    // ── Top Menu Headers ──
    public static string MenuFile => Pick("_File", "_Plik", "_Datei", "_Fichier", "_File", "_Archivo");
    public static string MenuEdit => Pick("_Edit", "_Edycja", "_Bearbeiten", "_Édition", "_Modifica", "_Editar");
    public static string MenuCmd => Pick("_Commands", "P_olecenia", "_Befehle", "_Commandes", "_Comandi", "_Comandos");
    public static string MenuView => Pick("_View", "_Widok", "_Ansicht", "_Affichage", "_Visualizza", "_Ver");
    public static string MenuNet => Pick("_Network", "_Sieć", "_Netzwerk", "_Réseau", "_Rete", "_Red");
    public static string MenuOpt => Pick("_Options", "_Konfiguracja", "_Einstellungen", "_Options", "_Opzioni", "_Opciones");
    public static string MenuHelp => Pick("_Help", "P_omoc", "_Hilfe", "_Aide", "_Aiuto", "A_yuda");

    // ── Top Menu Key Items ──
    public static string Undo => Pick("Undo", "Cofnij", "Rückgängig", "Annuler", "Annulla", "Deshacer");
    public static string Redo => Pick("Redo", "Ponów", "Wiederholen", "Rétablir", "Ripeti", "Rehacer");
    public static string FlatView => Pick(
        "Flat view (all files in subfolders)",
        "Wszystkie pliki z podfolderów (Widok płaski)",
        "Flache Ansicht (alle Dateien in Unterordnern)",
        "Vue à plat (tous les fichiers des sous-dossiers)",
        "Vista piatta (tutti i file nelle sottocartelle)",
        "Vista plana (todos los archivos en subcarpetas)");
    public static string Sidebar => Pick(
        "Sidebar (Places / Drives)",
        "Pasek boczny (Miejsca / Dyski)",
        "Seitenleiste (Orte / Laufwerke)",
        "Barre latérale (Emplacements / Disques)",
        "Barra laterale (Posizioni / Dischi)",
        "Barra lateral (Lugares / Unidades)");
    public static string PreviewPane => Pick("Live preview pane", "Boczny podgląd na żywo", "Vorschauleiste", "Volet d’aperçu", "Riquadro di anteprima", "Panel de vista previa");
    public static string HiddenFiles => Pick("Show hidden files", "Pokaż pliki ukryte", "Versteckte Dateien anzeigen", "Afficher les fichiers cachés", "Mostra file nascosti", "Mostrar archivos ocultos");
    public static string ToggleTheme => Pick("Toggle Dark / Light theme", "Przełącz motyw Dark / Light", "Dunkel / Hell umschalten", "Basculer sombre / clair", "Cambia tema scuro / chiaro", "Cambiar tema oscuro / claro");
    public static string Refresh => Pick("Refresh active panel", "Odśwież aktywny panel", "Aktives Panel aktualisieren", "Actualiser le panneau actif", "Aggiorna pannello attivo", "Actualizar panel activo");
    public static string SwitchPanel => Pick("Switch panel", "Przełącz panel", "Panel wechseln", "Changer de panneau", "Cambia pannello", "Cambiar panel");
    public static string PhotoImport => Pick("Import photos from phone / SD...", "Import zdjęć z telefonu / karty SD...", "Fotos von Telefon / SD importieren...", "Importer des photos (téléphone / SD)...", "Importa foto da telefono / SD...", "Importar fotos de teléfono / SD...");
    public static string FullGuide => Pick("Full user guide...", "Pełna instrukcja obsługi...", "Vollständige Anleitung...", "Guide d’utilisation complet...", "Guida completa...", "Guía completa de uso...");
    public static string Shortcuts => Pick("Keyboard shortcuts...", "Skróty klawiaturowe...", "Tastenkürzel...", "Raccourcis clavier...", "Scorciatoie da tastiera...", "Atajos de teclado...");
    public static string About => Pick("About MarGib Files...", "O programie MarGib Files...", "Über MarGib Files...", "À propos de MarGib Files...", "Informazioni su MarGib Files...", "Acerca de MarGib Files...");

    // ── Sidebar ──
    public static string SbPlaces => Pick("Places", "Miejsca", "Orte", "Emplacements", "Posizioni", "Lugares");
    public static string SbCloud => Pick("Cloud", "Chmura", "Cloud", "Nuage", "Cloud", "Nube");
    public static string SbDrives => Pick("Drives", "Dyski", "Laufwerke", "Disques", "Dischi", "Unidades");
    public static string SbTools => Pick("Tools", "Narzędzia", "Werkzeuge", "Outils", "Strumenti", "Herramientas");
    public static string Desktop => Pick("Desktop", "Pulpit", "Schreibtisch", "Bureau", "Scrivania", "Escritorio");
    public static string Downloads => Pick("Downloads", "Pobrane", "Downloads", "Téléchargements", "Download", "Descargas");
    public static string Documents => Pick("Documents", "Dokumenty", "Dokumente", "Documents", "Documenti", "Documentos");
    public static string Pictures => Pick("Pictures", "Obrazy", "Bilder", "Images", "Immagini", "Imágenes");
    public static string Music => Pick("Music", "Muzyka", "Musik", "Musique", "Musica", "Música");
    public static string Videos => Pick("Videos", "Wideo", "Videos", "Vidéos", "Video", "Vídeos");
    public static string Home => Pick("Home", "Dom", "Benutzer", "Accueil", "Home", "Inicio");
    public static string Free => Pick("free", "wolne", "frei", "libres", "liberi", "libres");
    public static string SbPhotoImport => Pick("Photo Import", "Import zdjęć", "Fotoimport", "Import photo", "Importa foto", "Importar fotos");
    public static string SbTip => Pick(
        "Click: active panel • Alt+click: opposite panel",
        "Kliknij: aktywny panel • Alt+klik: drugi panel",
        "Klick: aktives Panel • Alt+Klick: anderes Panel",
        "Clic : panneau actif • Alt+clic : autre panneau",
        "Clic: pannello attivo • Alt+clic: altro pannello",
        "Clic: panel activo • Alt+clic: otro panel");
    public static string EjectTip => Pick("Safely eject", "Bezpiecznie wysuń", "Sicher auswerfen", "Éjecter en toute sécurité", "Espelli in sicurezza", "Expulsar con seguridad");

    // ── Common Buttons ──
    public static string Close => Pick("Close", "Zamknij", "Schließen", "Fermer", "Chiudi", "Cerrar");
    public static string DocsOnline => Pick("🌐 Full Docs on GitHub", "🌐 Pełna dokumentacja online", "🌐 Doku auf GitHub", "🌐 Doc complète sur GitHub", "🌐 Documentazione su GitHub", "🌐 Docs en GitHub");
}
