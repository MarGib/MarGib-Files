//! Drawn icons: symbols of commands and places, and pictures of files. All are paths in a box of 24×24.

use super::style::{rgba, theme, theme_at};
use gtk::prelude::*;
use gtk::subclass::prelude::*;
use gtk::{gdk, glib, graphene, gsk};
use margib_core::theme::{Color, Kind, Theme};
use std::cell::{Cell, RefCell};
use std::collections::HashMap;

/// Symbols with one half filled
const HALVES: [(&str, &str); 4] = [
    ("bookmarked", "M7,3.5 H17 V20.5 L12,16.5 L7,20.5 Z"),
    ("toggleDark", "M12,2.5 V21.5 A9.5,9.5 0 0,1 12,2.5 Z"),
    ("otherRight", "M12,5 H20 A1.5,1.5 0 0,1 21.5,6.5 V17.5 A1.5,1.5 0 0,1 20,19 H12 Z M5,8 L10,12 L5,16 Z"),
    ("otherLeft", "M12,5 H4 A1.5,1.5 0 0,0 2.5,6.5 V17.5 A1.5,1.5 0 0,0 4,19 H12 Z M19,8 L14,12 L19,16 Z"),
];

/// Symbols by name. Commands have the name of the command.
const SYMBOLS: &[(&str, &str)] = &[
    // Toolbar
    ("newFolder", "M2,6 A2,2 0 0,1 4,4 H9 L11,6 H20 A2,2 0 0,1 22,8 V18 A2,2 0 0,1 20,20 H4 A2,2 0 0,1 2,18 Z M12,10 V16 M9,13 H15"),
    ("search", "M10.5,3 A7.5,7.5 0 1,0 10.5,18 A7.5,7.5 0 1,0 10.5,3 M16,16 L21,21"),
    ("siteManager", "M12,2 A10,10 0 1,0 12,22 A10,10 0 1,0 12,2 M2,12 H22 M12,2 A14,14 0 0,1 16,12 A14,14 0 0,1 12,22 M12,2 A14,14 0 0,0 8,12 A14,14 0 0,0 12,22"),
    ("photosFromPhone", "M7,2 H17 A2,2 0 0,1 19,4 V20 A2,2 0 0,1 17,22 H7 A2,2 0 0,1 5,20 V4 A2,2 0 0,1 7,2 Z M10,18 H14"),
    ("comparePanels", "M5,4 H19 A2,2 0 0,1 21,6 V18 A2,2 0 0,1 19,20 H5 A2,2 0 0,1 3,18 V6 A2,2 0 0,1 5,4 Z M8,10 H16 M8,14 H16 M14,7 L10,17"),
    ("syncFolders", "M20,12 A8,8 0 0,1 6.3,17.7 M4,12 A8,8 0 0,1 17.7,6.3 M17,3 V7 H21 M7,21 V17 H3"),
    ("multiRename", "M3,19 L7.5,5 L12,19 M4.8,14 H10.2 M16,4 H20 M16,20 H20 M18,4 V20"),
    ("pack", "M3,7 L5,4 H19 L21,7 V19 A2,2 0 0,1 19,21 H5 A2,2 0 0,1 3,19 Z M3,7 H21 M9,12 H15"),
    ("unpack", "M12,2 L21,6.5 V17.5 L12,22 L3,17.5 V6.5 Z M3,6.5 L12,11 L21,6.5 M12,11 V22"),
    ("checksums", "M4,9 H20 M4,15 H20 M10,3 L8,21 M16,3 L14,21"),
    ("folderSizes", "M12,2 A10,10 0 1,0 22,12 H12 Z M15,2.5 A9,9 0 0,1 21.5,9 H15 Z"),
    ("terminalHere", "M4,4 H20 A2,2 0 0,1 22,6 V18 A2,2 0 0,1 20,20 H4 A2,2 0 0,1 2,18 V6 A2,2 0 0,1 4,4 Z M7,9 L10.5,12 L7,15 M12.5,15 H17"),
    ("toggleHidden", "M2,12 C5,6 19,6 22,12 C19,18 5,18 2,12 Z M12,9 A3,3 0 1,0 12,15 A3,3 0 1,0 12,9 M4,4 L20,20"),
    ("toggleDark", "M12,2.5 A9.5,9.5 0 1,0 12,21.5 A9.5,9.5 0 1,0 12,2.5"),
    ("togglePreview", "M3,4 H21 A2,2 0 0,1 23,6 V18 A2,2 0 0,1 21,20 H3 A2,2 0 0,1 1,18 V6 A2,2 0 0,1 3,4 Z M15,4 V20"),
    // Menus
    ("newTab", "M3,9 V19 A1.5,1.5 0 0,0 4.5,20.5 H19.5 A1.5,1.5 0 0,0 21,19 V9 Z M3,9 V5 A1.5,1.5 0 0,1 4.5,3.5 H11 L13,9 M12,12 V18 M9,15 H15"),
    ("newFile", "M6,2 H14 L19,7 V22 H6 Z M14,2 V7 H19 M12.5,11 V18 M9,14.5 H16"),
    ("openSelected", "M2.5,19 V6 A1.5,1.5 0 0,1 4,4.5 H9 L11,7 H18 A1.5,1.5 0 0,1 19.5,8.5 V10.5 M2.5,19 L6,10.5 H22.5 L19,19 A1.5,1.5 0 0,1 17.6,20 H3.5 A1,1 0 0,1 2.5,19 Z"),
    ("quickLook", "M2,12 C5,6 19,6 22,12 C19,18 5,18 2,12 Z M12,9 A3,3 0 1,0 12,15 A3,3 0 1,0 12,9"),
    ("view", "M6,2 H14 L19,7 V22 H6 Z M14,2 V7 H19 M9,12 H16 M9,16 H16"),
    ("edit", "M4,20 L5,15.5 L16.5,4 L20,7.5 L8.5,19 Z M14,6.5 L17.5,10"),
    ("copyToOther", "M3,4 H12 V15 H3 Z M15,8 H21 V20 H9 V18 M11,9.5 H18 M15.5,7 L18,9.5 L15.5,12"),
    ("moveToOther", "M3,5 H10 V19 H3 Z M13,12 H21 M17.5,8.5 L21,12 L17.5,15.5"),
    (
        "rename",
        "M12,5 H4 A1.5,1.5 0 0,0 2.5,6.5 V17.5 A1.5,1.5 0 0,0 4,19 H12 M18,5 H20 A1.5,1.5 0 0,1 21.5,6.5 V17.5 A1.5,1.5 0 0,1 20,19 H18 M15,2.5 V21.5 M12.5,2.5 H17.5 M12.5,21.5 H17.5 M6,9 V15",
    ),
    ("duplicate", "M8,8 H20 V20 H8 Z M16,8 V4 H4 V16 H8 M14,11 V17 M11,14 H17"),
    ("tags", "M3,4 V11 L12.5,20.5 A1.5,1.5 0 0,0 14.6,20.5 L20.5,14.6 A1.5,1.5 0 0,0 20.5,12.5 L11,3 H4 Z M7.5,6.5 A1.2,1.2 0 1,0 7.51,6.5"),
    ("browseArchive", "M3,7 L5,4 H19 L21,7 V11 M3,7 V19 A2,2 0 0,0 5,21 H11 M3,7 H21 M16.5,13 A3.5,3.5 0 1,0 16.51,13 M19,19 L21.5,21.5"),
    ("splitFile", "M5,3 H19 V9 H5 Z M5,15 H19 V21 H5 Z M2,12 H5 M8,12 H11 M14,12 H17 M20,12 H22"),
    ("joinFiles", "M5,3 H19 V21 H5 Z M12,6 V10 M10,8.5 L12,10.5 L14,8.5 M12,18 V14 M10,15.5 L12,13.5 L14,15.5"),
    ("encrypt", "M5,11 H19 V21 H5 Z M8,11 V7 A4,4 0 0,1 16,7 V11 M12,15 V17.5"),
    ("decrypt", "M5,11 H19 V21 H5 Z M8,11 V7 A4,4 0 0,1 15.6,5.4 M12,15 V17.5"),
    ("createManifest", "M6,2 H14 L19,7 V22 H6 Z M14,2 V7 H19 M9,12 H16 M9,16 H16 M11.5,10 L10.5,18 M14.5,10 L13.5,18"),
    ("verifyManifest", "M6,2 H14 L19,7 V22 H6 Z M14,2 V7 H19 M9,14.5 L11.5,17 L16,12"),
    ("metadata", "M12,2.5 A9.5,9.5 0 1,0 12,21.5 A9.5,9.5 0 1,0 12,2.5 M12,11 V17 M12,7 V7.2"),
    ("exportList", "M4,4 H14 M4,9 H12 M4,14 H10 M4,19 H9 M17,9 V20 M13.5,16.5 L17,20 L20.5,16.5"),
    ("revealInFinder", "M2,6 A2,2 0 0,1 4,4 H9 L11,6 H20 A2,2 0 0,1 22,8 V18 A2,2 0 0,1 20,20 H4 A2,2 0 0,1 2,18 Z M8,15.5 L15,10.5 M10.5,10.5 H15 V15"),
    ("moveToTrash", "M4,6.5 H20 M9,6.5 V4 H15 V6.5 M6,6.5 L7,21 H17 L18,6.5 M10,10.5 V17 M14,10.5 V17"),
    ("deleteForever", "M4,6.5 H20 M9,6.5 V4 H15 V6.5 M6,6.5 L7,21 H17 L18,6.5 M9.8,11 L14.2,17 M14.2,11 L9.8,17"),
    ("settings", "M4,7 H13 M19,7 H20 M16,4.5 A2.5,2.5 0 1,0 16.01,4.5 M4,17 H5 M11,17 H20 M8,14.5 A2.5,2.5 0 1,0 8.01,14.5"),
    ("closeOtherTabs", "M7,8 V4.5 H20.5 V16 H17 M3,8 H17 V20 H3 Z M7.5,11.5 L12.5,16.5 M12.5,11.5 L7.5,16.5"),
    ("reopenTab", "M3,9 V19 A1.5,1.5 0 0,0 4.5,20.5 H19.5 A1.5,1.5 0 0,0 21,19 V9 Z M3,9 V5 A1.5,1.5 0 0,1 4.5,3.5 H11 L13,9 M12,17.5 V12 M9.5,14.3 L12,11.8 L14.5,14.3"),
    ("closeTab", "M3,9 V19 A1.5,1.5 0 0,0 4.5,20.5 H19.5 A1.5,1.5 0 0,0 21,19 V9 Z M3,9 V5 A1.5,1.5 0 0,1 4.5,3.5 H11 L13,9 M9.5,12.5 L14.5,17.5 M14.5,12.5 L9.5,17.5"),
    ("performClose", "M6,6 L18,18 M18,6 L6,18"),
    ("undo", "M8,4 L3.5,8.5 L8,13 M3.5,8.5 H15 A5.5,5.5 0 0,1 15,19.5 H8"),
    ("redo", "M16,4 L20.5,8.5 L16,13 M20.5,8.5 H9 A5.5,5.5 0 0,0 9,19.5 H16"),
    ("cut", "M6,15 A3,3 0 1,0 6.01,15 M18,15 A3,3 0 1,0 18.01,15 M7.8,15.6 L16.5,3 M16.2,15.6 L7.5,3"),
    ("pageText", "M6,2 H14 L19,7 V22 H6 Z M14,2 V7 H19 M9.5,12 H15.5 M9.5,16 H15.5"),
    ("copy", "M8,8 H20 V21 H8 Z M16,8 V3 H4 V16 H8"),
    ("paste", "M8,4 H5 V21 H19 V4 H16 M8,2.5 H16 V6.5 H8 Z M9,12 H15 M9,16 H15"),
    ("pasteMove", "M8,4 H5 V21 H19 V4 H16 M8,2.5 H16 V6.5 H8 Z M8.5,14 H15 M12.5,11 L15.5,14 L12.5,17"),
    ("copyPath", "M10,14 A4,4 0 0,0 15.7,14 L19.2,10.5 A4,4 0 0,0 13.5,4.8 L12,6.3 M14,10 A4,4 0 0,0 8.3,10 L4.8,13.5 A4,4 0 0,0 10.5,19.2 L12,17.7"),
    ("selectAll", "M4,4 H20 V20 H4 Z M8,12.5 L11,15.5 L16.5,9"),
    ("openWith", "M4,4 H10 V10 H4 Z M14,4 H20 V10 H14 Z M4,14 H10 V20 H4 Z M17,14 V20 M14,17 H20"),
    ("selectPattern", "M4,12 H20 M12,4 V20 M6.3,6.3 L17.7,17.7 M17.7,6.3 L6.3,17.7"),
    ("deselectPattern", "M12,2.5 A9.5,9.5 0 1,0 12,21.5 A9.5,9.5 0 1,0 12,2.5 M7.5,12 H16.5"),
    ("invertSelection", "M4,4 H14 V14 H4 Z M10,17 V20 H20 V10 H17"),
    ("focusFilter", "M4,7 H20 M7,12 H17 M10,17 H14"),
    ("toggleSidebar", "M3,4 H21 A2,2 0 0,1 23,6 V18 A2,2 0 0,1 21,20 H3 A2,2 0 0,1 1,18 V6 A2,2 0 0,1 3,4 Z M8.5,4 V20"),
    ("toggleCommandLine", "M3,5 L9,12 L3,19 M12,19 H21"),
    ("toggleKeyBar", "M2,6 H22 V18 H2 Z M5.5,10 H6 M10,10 H10.5 M14,10 H14.5 M18,10 H18.5 M7,14.5 H17"),
    ("toggleFlat", "M4,5 H20 M4,10 H20 M4,15 H20 M4,20 H20"),
    ("sort", "M7,4 V20 M3.5,16.5 L7,20 L10.5,16.5 M17,20 V4 M13.5,7.5 L17,4 L20.5,7.5"),
    (
        "theme",
        "M12,2.5 A9.5,9.5 0 1,0 12,21.5 C14,21.5 13.5,19.5 13,18.5 C12.3,17 13.3,15.5 15,15.5 H18 A3.5,3.5 0 0,0 21.5,12 C21.5,6.5 17.5,2.5 12,2.5 Z M7,11 V11.2 M10,6.8 V7 M15,7 V7.2",
    ),
    ("icons", "M4,4 H10 V10 H4 Z M14,4 H20 V10 H14 Z M4,14 H10 V20 H4 Z M17,14 A3,3 0 1,0 17.01,14"),
    ("language", "M12,2.5 A9.5,9.5 0 1,0 12,21.5 A9.5,9.5 0 1,0 12,2.5 M2.5,12 H21.5 M12,2.5 A13,13 0 0,1 12,21.5 M12,2.5 A13,13 0 0,0 12,21.5"),
    ("refresh", "M20,12 A8,8 0 1,1 17.6,6.3 M18.5,2.5 V7 H14"),
    ("switchToolbar", "M3,4 H21 V20 H3 Z M3,9 H21 M6,6.5 H7 M10,6.5 H11"),
    ("customizeToolbar", "M3,4 H21 V20 H3 Z M3,9 H21 M12,12 V17 M9.5,14.5 H14.5"),
    ("switchFullScreen", "M9,4 H4 V9 M15,4 H20 V9 M9,20 H4 V15 M15,20 H20 V15"),
    ("goBack", "M20,12 H4 M10,6 L4,12 L10,18"),
    ("goForward", "M4,12 H20 M14,6 L20,12 L14,18"),
    ("goUp", "M12,20 V4 M6,10 L12,4 L18,10"),
    ("goHome", "M3,11 L12,3 L21,11 M5,10 V20 H19 V10"),
    ("editPath", "M3,6 H21 V18 H3 Z M6.5,9.5 V14.5 M9.5,14.5 H17"),
    ("disk", "M7,5 H17 L21,13 V18 A1.5,1.5 0 0 1 19.5,19.5 H4.5 A1.5,1.5 0 0 1 3,18 V13 Z M3,13 H21 M17,16.3 H17.1"),
    ("switchPanel", "M3,4 H21 V20 H3 Z M12,4 V20 M14.5,12 H18.5 M16.8,10 L18.8,12 L16.8,14"),
    ("sameFolder", "M3,4 H21 V20 H3 Z M12,4 V20 M5.5,10.5 H9.5 M5.5,13.5 H9.5 M14.5,10.5 H18.5 M14.5,13.5 H18.5"),
    ("otherRight", "M4,5 H20 A1.5,1.5 0 0,1 21.5,6.5 V17.5 A1.5,1.5 0 0,1 20,19 H4 A1.5,1.5 0 0,1 2.5,17.5 V6.5 A1.5,1.5 0 0,1 4,5 Z"),
    ("otherLeft", "M4,5 H20 A1.5,1.5 0 0,1 21.5,6.5 V17.5 A1.5,1.5 0 0,1 20,19 H4 A1.5,1.5 0 0,1 2.5,17.5 V6.5 A1.5,1.5 0 0,1 4,5 Z"),
    ("swapPanels", "M3,8 H20 M16.5,4.5 L20,8 L16.5,11.5 M21,16 H4 M7.5,12.5 L4,16 L7.5,19.5"),
    ("nextTab", "M4,6 L10,12 L4,18 M12,6 L18,12 L12,18"),
    ("previousTab", "M20,6 L14,12 L20,18 M12,6 L6,12 L12,18"),
    ("toggleAutoSync", "M12,2.5 A9.5,9.5 0 1,0 12,21.5 A9.5,9.5 0 1,0 12,2.5 M12,6.5 V12 L16,14.5"),
    ("diffFiles", "M3,4 H10 V20 H3 Z M14,4 H21 V20 H14 Z M5.5,8.5 H7.5 M5.5,12 H7.5 M16.5,8.5 H18.5 M16.5,15.5 H18.5"),
    ("findDuplicates", "M7,7 H17 V21 H7 Z M10,4 H20 V17 M10,11 H14 M10,14.5 H14"),
    ("macros", "M13,2.5 L4.5,13.5 H11 L10,21.5 L19,10 H12.5 Z"),
    ("connectSMB", "M3,4 H21 V15 H3 Z M12,15 V19 M6,20.5 H18 M8,9.5 H16"),
    ("disconnect", "M8,3 V8 M16,3 V8 M5.5,8 H18.5 V11 A6.5,6.5 0 0,1 12,17.5 V21.5 M3,21 L21,3"),
    ("help", "M12,2.5 A9.5,9.5 0 1,0 12,21.5 A9.5,9.5 0 1,0 12,2.5 M9.2,9.3 A2.9,2.9 0 1,1 12,12.6 V14 M12,17 V17.2"),
    ("shortcuts", "M2,6 H22 V18 H2 Z M5.5,10 H6 M10,10 H10.5 M14,10 H14.5 M18,10 H18.5 M7,14.5 H17"),
    ("checkForUpdates", "M12,3 V15 M7,10 L12,15 L17,10 M4,20 H20"),
    ("problemLog", "M5,3 H15 L19,7 V21 H5 Z M12,9 V14 M12,17 V17.2"),
    ("aboutAuthor", "M12,3.5 A4,4 0 1,0 12.01,3.5 M4,20.5 A8,7 0 0,1 20,20.5"),
    ("blog", "M4,4 H20 V20 H4 Z M7.5,8.5 H16.5 M7.5,12 H16.5 M7.5,15.5 H12.5"),
    ("homePage", "M12,3 A9,9 0 1,0 12,21 A9,9 0 1,0 12,3 M3,12 H21 M12,3 A13,13 0 0,1 12,21 M12,3 A13,13 0 0,0 12,21"),
    ("linkedin", "M4,4 H20 V20 H4 Z M8,11 V16 M8,8 V8.2 M12,16 V11 M12,13 A2,2 0 0,1 16,13 V16"),
    ("license", "M6,2 H14 L19,7 V22 H6 Z M14,2 V7 H19 M12.5,10.5 A2.5,2.5 0 1,0 12.51,10.5 M11,15 V19.5 L12.5,18.3 L14,19.5 V15"),
    // Places
    ("desktop", "M3,4 H21 V16 H3 Z M8,20 H16 M12,16 V20"),
    ("downloads", "M12,3 V15 M7,10 L12,15 L17,10 M4,20 H20"),
    ("documents", "M6,2 H14 L19,7 V22 H6 Z M14,2 V7 H19 M9,13 H16 M9,17 H14"),
    ("pictures", "M3,5 H21 V19 H3 Z M8,10 A1.5,1.5 0 1,0 8.01,10 M3,16 L8,11 L13,16 L16,13 L21,18"),
    ("music", "M9,18 V6 L20,4 V16 M9,18 A2.5,2.5 0 1,1 4,18 A2.5,2.5 0 1,1 9,18 M20,16 A2.5,2.5 0 1,1 15,16 A2.5,2.5 0 1,1 20,16"),
    ("videos", "M3,6 H15 V18 H3 Z M15,10 L21,7 V17 L15,14 Z"),
    ("cloud", "M7,18 H18 A4,4 0 0,0 18,10 A5.5,5.5 0 0,0 7.2,8.5 A4,4 0 0,0 7,18 Z"),
    ("usb", "M8,3 H16 V9 H8 Z M6,9 H18 V18 A3,3 0 0 1 15,21 H9 A3,3 0 0 1 6,18 Z M10.5,5.8 V6.2 M13.5,5.8 V6.2"),
    ("network", "M12,3 A9,9 0 1,0 12,21 A9,9 0 1,0 12,3 M3,12 H21 M12,3 A13,13 0 0,1 12,21 M12,3 A13,13 0 0,0 12,21"),
    ("bookmark", "M12,4.5 L14.3,9.4 L19.6,10 L15.6,13.6 L16.8,18.9 L12,16.2 L7.2,18.9 L8.4,13.6 L4.4,10 L9.7,9.4 Z"),
    // Buttons
    ("numbers", "M4,5 L5.5,4 V9 M4,9 H7 M4,14 A1.5,1.5 0 0 1 7,14.5 L4,19 H7 M11,6.5 H21 M11,12 H21 M11,17.5 H21"),
    ("colors", "M8.5,7 L3.5,12 L8.5,17 M15.5,7 L20.5,12 L15.5,17 M13.5,4.5 L10.5,19.5"),
    ("wrap", "M3,6 H21 M3,12 H17.5 A3.2,3.2 0 0 1 17.5,18.4 H12 M14.5,15.8 L11.8,18.4 L14.5,21 M3,18.4 H8"),
    ("spaces", "M18,4.5 H10 A4,4 0 0 0 10,12.5 H12 M12,4.5 V20 M16.5,4.5 V20"),
    ("tidy", "M4,20 L14,10 M16,3 V8 M13.5,5.5 H18.5 M20,11 V14 M18.5,12.5 H21.5 M9,4 V6 M8,5 H10"),
    (
        "gitWindow",
        "M7,8.2 V15.8 M7,8.2 A2.6,2.6 0 1,0 6.99,3 A2.6,2.6 0 1,0 7,8.2 M7,21 A2.6,2.6 0 1,0 6.99,15.8 A2.6,2.6 0 1,0 7,21 M17.5,9.7 A2.6,2.6 0 1,0 17.49,4.5 A2.6,2.6 0 1,0 17.5,9.7 V10.5 A3,3 0 0,1 14.5,13.5 H10 A3,3 0 0,0 7,15.8",
    ),
    ("gitDiff", "M2,12 C5,6.5 9,5 12,5 C15,5 19,6.5 22,12 C19,17.5 15,19 12,19 C9,19 5,17.5 2,12 Z M9,12 H15 M12,9 V15"),
    ("gitHistory", "M12,3 A9,9 0 1,0 12.01,3 Z M12,7.5 V12 L15.5,14"),
    ("gitChanged", "M9,6 H20 M9,12 H20 M9,18 H20 M4.5,6 V6.2 M4.5,12 V12.2 M4.5,18 V18.2"),
    ("gitFetch", "M19.5,8 A8,8 0 0,0 5,8.5 M4.5,4.5 V9 H9 M4.5,16 A8,8 0 0,0 19,15.5 M19.5,19.5 V15 H15"),
    ("gitPull", "M12,4 V15 M7,10.5 L12,15.5 L17,10.5 M5,20 H19"),
    ("gitPush", "M12,20 V9 M7,13 L12,8 L17,13 M5,4 H19"),
    ("gitWeb", "M12,3 A9,9 0 1,0 12.01,3 Z M3,12 H21 M12,3 C8,7.5 8,16.5 12,21 M12,3 C16,7.5 16,16.5 12,21"),
    ("gitLink", "M10,14 L14,10 M8.5,11 L6,13.5 A3.3,3.3 0 0,0 10.5,18 L13,15.5 M11,8.5 L13.5,6 A3.3,3.3 0 0,1 18,10.5 L15.5,13"),
    ("gitAside", "M4,13 L6.5,5.5 H17.5 L20,13 V18.5 H4 Z M4,13 H9 A3,3 0 0,0 15,13 H20"),
    ("gitRestore", "M4,4.5 V9.5 H9 M4.5,9.5 A8.3,8.3 0 1,1 4,14"),
    ("backup", "M12,3 L20,6 V11.5 C20,16.5 16.5,20 12,21.5 C7.5,20 4,16.5 4,11.5 V6 Z M8.4,11.8 L11,14.4 L15.8,9.4"),
    ("shield", "M12,3 L20,6 V11.5 C20,16.5 16.5,20 12,21.5 C7.5,20 4,16.5 4,11.5 V6 Z M12,8 V12.5 M12,16 V16.2"),
    ("computer", "M5,5.5 H19 V16 H5 Z M2,19 H22"),
    ("back", "M14,6 L8,12 L14,18"),
    ("person", "M12,3.5 A4,4 0 1,0 12.01,3.5 Z M4.5,20.5 A7.5,7.5 0 0,1 19.5,20.5"),
    ("forward", "M10,6 L16,12 L10,18"),
    ("up", "M6,14.5 L12,8.5 L18,14.5"),
    ("down", "M6,9.5 L12,15.5 L18,9.5"),
    ("filter", "M5,8 H19 M7.5,12 H16.5 M10,16 H14"),
    ("plus", "M12,5.5 V18.5 M5.5,12 H18.5"),
    ("minus", "M5.5,12 H18.5"),
    ("close", "M6.5,6.5 L17.5,17.5 M17.5,6.5 L6.5,17.5"),
    ("minimize", "M6,12.5 H18"),
    ("maximize", "M6.5,6.5 H17.5 V17.5 H6.5 Z"),
    ("check", "M5,12.5 L10,17.5 L19.5,7"),
    ("pause", "M9,5.5 V18.5 M15,5.5 V18.5"),
    ("play", "M8,5.5 L18.5,12 L8,18.5 Z"),
    ("sound", "M3,9.5 H7 L12,5 V19 L7,14.5 H3 Z M15,9 A4.2,4.2 0 0,1 15,15 M17.5,6.2 A7.8,7.8 0 0,1 17.5,17.8"),
    ("muted", "M3,9.5 H7 L12,5 V19 L7,14.5 H3 Z M15.5,9.5 L20.5,14.5 M20.5,9.5 L15.5,14.5"),
    ("skipBack", "M6.5,5.5 V18.5 M18,5.5 L9.5,12 L18,18.5 Z"),
    ("skipForward", "M17.5,5.5 V18.5 M6,5.5 L14.5,12 L6,18.5 Z"),
    ("foldPanel", "M3,4 H21 V20 H3 Z M16,4 V20 M6.5,12 H12.5 M10,9.5 L12.5,12 L10,14.5"),
    ("foldLeft", "M20,12 H8.5 M13.5,7 L8.5,12 L13.5,17 M4.5,5.5 V18.5"),
    ("toPanel", "M4,12 H15.5 M10.5,7 L15.5,12 L10.5,17 M19.5,5.5 V18.5"),
    (
        "share",
        "M6,9.5 A2.5,2.5 0 1,0 6,14.5 A2.5,2.5 0 1,0 6,9.5 M17.5,3.5 A2.5,2.5 0 1,0 17.5,8.5 A2.5,2.5 0 1,0 17.5,3.5 M17.5,15.5 A2.5,2.5 0 1,0 17.5,20.5 A2.5,2.5 0 1,0 17.5,15.5 M8.2,10.8 L15.3,7.1 M8.2,13.2 L15.3,16.9",
    ),
    ("mail", "M3,5.5 H21 V18.5 H3 Z M3.5,6.5 L12,13 L20.5,6.5"),
    ("bluetooth", "M7,7.5 L17,16.5 L12,21 V3 L17,7.5 L7,16.5"),
    ("chat", "M4,4.5 H20 V16.5 H10.5 L6,20.5 V16.5 H4 Z"),
    ("notes", "M4.5,4 H19.5 V14 L14,20 H4.5 Z M19.5,14 H14 V20"),
    ("placeMark", "M12,21 C8,16.2 6,13 6,9.8 A6,6 0 0,1 18,9.8 C18,13 16,16.2 12,21 Z M12,7.7 A2.1,2.1 0 1,0 12.01,7.7"),
    ("grip", "M9,6 V6.2 M15,6 V6.2 M9,12 V12.2 M15,12 V12.2 M9,18 V18.2 M15,18 V18.2"),
    ("list", "M4,5 H9 V10 H4 Z M4,14 H9 V19 H4 Z M12.5,7.5 H20 M12.5,16.5 H20"),
    ("more", "M5.5,11.6 A0.5,0.5 0 1,0 5.51,11.6 M12,11.6 A0.5,0.5 0 1,0 12.01,11.6 M18.5,11.6 A0.5,0.5 0 1,0 18.51,11.6"),
    ("rotate", "M19.5,12 A7.5,7.5 0 1,1 16.5,6 M17.5,2.2 V6.7 H13"),
    ("subtitles", "M3,5 H21 V19 H3 Z M10.2,10.5 A2.2,2.2 0 1,0 10.2,13.5 M17.2,10.5 A2.2,2.2 0 1,0 17.2,13.5"),
    ("fullScreen", "M14,10 L20,4 M14.5,4 H20 V9.5 M10,14 L4,20 M9.5,20 H4 V14.5"),
    ("eject", "M5,14 L12,6 L19,14 Z M5,18.5 H19"),
    ("arrow", "M4,12 H20 M14,6 L20,12 L14,18"),
    // Reading
    ("viewPages", "M7,2.5 H17 V10 H7 Z M7,14 H17 V21.5 H7 Z"),
    ("viewBook", "M12,6.5 C9.5,4.6 6,4.3 2.5,5 V18.5 C6,17.8 9.5,18.1 12,20 C14.5,18.1 18,17.8 21.5,18.5 V5 C18,4.3 14.5,4.6 12,6.5 Z M12,6.5 V20"),
    ("contents", "M9,6 H20.5 M9,12 H20.5 M9,18 H20.5 M4,6 H4.1 M4,12 H4.1 M4,18 H4.1"),
    ("bookmark", "M7,3.5 H17 V20.5 L12,16.5 L7,20.5 Z"),
    ("bookmarked", "M7,3.5 H17 V20.5 L12,16.5 L7,20.5 Z"),
    ("rotate", "M19.5,12 A7.5,7.5 0 1,1 16.5,6 M17,2 V6.5 H12.5"),
    ("fitWidth", "M3.5,4.5 V19.5 M20.5,4.5 V19.5 M6.5,12 H17.5 M9.5,9 L6.5,12 L9.5,15 M14.5,9 L17.5,12 L14.5,15"),
    ("fitPage", "M6,2.5 H18 V21.5 H6 Z M12,6.5 V17.5 M9.5,9 L12,6.5 L14.5,9 M9.5,15 L12,17.5 L14.5,15"),
    ("lock", "M6,11 H18 V20.5 H6 Z M8.5,11 V7.5 A3.5,3.5 0 0,1 15.5,7.5 V11"),
    ("warning", "M12,3.5 L21.5,20 H2.5 Z M12,10 V14.5 M12,17 V17.2"),
];

const PAGE: &str = "M6.5,2 H14.5 L19,6.5 V20.5 A1.5,1.5 0 0 1 17.5,22 H6.5 A1.5,1.5 0 0 1 5,20.5 V3.5 A1.5,1.5 0 0 1 6.5,2 Z";
const FOLD: &str = "M14.5,2 L19,6.5 H16 A1.5,1.5 0 0 1 14.5,5 Z";
const LINES: &str = "M8.5,11 H15.5 M8.5,14 H15.5 M8.5,17 H12.5";
const FOLDER_BACK: &str = "M2,6 A2,2 0 0 1 4,4 H8.6 A2,2 0 0 1 10,4.6 L11.4,6 H20 A2,2 0 0 1 22,8 V12 H2 Z";
const FOLDER_FRONT: &str = "M2,10 A1.5,1.5 0 0 1 3.5,8.5 H20.5 A1.5,1.5 0 0 1 22,10 V18.5 A2,2 0 0 1 20,20.5 H4 A2,2 0 0 1 2,18.5 Z";

/// The two colors of the page, and what is drawn on it as lines and as shapes.
fn page_of(kind: Kind) -> (u32, u32, &'static str, &'static str) {
    match kind {
        Kind::Pdf => (0xf87171, 0xdc2626, "M8.5,17.5 H15.5", "M8.5,10 H15.5 V15 H8.5 Z"),
        Kind::Img => (0xe879f9, 0xa21caf, "", "M7.2,18 L10.6,12.8 L12.7,15.8 L14,14.2 L16.8,18 Z M14.6,9.6 A1.3,1.3 0 1 1 14.59,9.6 Z"),
        Kind::Doc => (0x60a5fa, 0x2563eb, LINES, ""),
        Kind::Book => (0x60a5fa, 0x2563eb, "M12,11.2 V18 M12,11.2 C10.5,10.2 9,10 7.6,10.2 V17 C9,16.8 10.5,17 12,18 C13.5,17 15,16.8 16.4,17 V10.2 C15,10 13.5,10.2 12,11.2", ""),
        Kind::Sheet => (0x4ade80, 0x16a34a, "M8.5,10.5 H15.5 V17.5 H8.5 Z M8.5,14 H15.5 M12,10.5 V17.5", ""),
        Kind::Zip => (0xfdba74, 0xea580c, "M12,9.8 L15.8,11.8 V16 L12,18 L8.2,16 V11.8 Z M8.2,11.8 L12,13.8 L15.8,11.8 M12,13.8 V18", ""),
        Kind::Audio => (0xfb7185, 0xe11d48, "M10.6,16.4 V10.8 L15,9.8 V15.4", "M9.2,15 A1.6,1.6 0 1 1 9.19,15 Z M13.6,14 A1.6,1.6 0 1 1 13.59,14 Z"),
        Kind::Video => (0x5eead4, 0x0891b2, "", "M9.6,10 L16,14 L9.6,18 Z"),
        Kind::Code => (0xa5b4fc, 0x4f46e5, "M10,11.3 L7.6,14 L10,16.7 M14,11.3 L16.4,14 L14,16.7", ""),
        Kind::Exe => (0x94d4a8, 0x3f8f5f, "M8,10.5 H16 V17.5 H8 Z", "M8,10.5 H16 V12.6 H8 Z"),
        Kind::Text => (0xa3acba, 0x64748b, LINES, ""),
        Kind::Link => (0xa3acba, 0x64748b, "M9,17 L15,11 M10.5,11 H15 V15.5", ""),
        _ => (0xb4bcc8, 0x7c8798, "", ""),
    }
}

thread_local! {
    static PATHS: RefCell<HashMap<&'static str, gsk::Path>> = RefCell::default();
}

/// Paths are read from their text once.
fn path(data: &'static str) -> gsk::Path {
    PATHS.with_borrow_mut(|paths| paths.entry(data).or_insert_with(|| gsk::Path::parse(data).expect(data)).clone())
}

fn stroke(width: f32) -> gsk::Stroke {
    gsk::Stroke::builder(width).line_cap(gsk::LineCap::Round).line_join(gsk::LineJoin::Round).build()
}

/// Draws a symbol as lines of one color into a square.
pub fn draw_symbol(snapshot: &gtk::Snapshot, name: &str, x: f32, y: f32, size: f32, color: &gdk::RGBA) {
    let Some((_, data)) = SYMBOLS.iter().find(|s| s.0 == name) else { return };
    snapshot.save();
    snapshot.translate(&graphene::Point::new(x, y));
    snapshot.scale(size / 24.0, size / 24.0);
    snapshot.append_stroke(&path(data), &stroke(2.0), color);
    snapshot.restore();
}

const FOLDER: (Color, Color) = (Color::hex(0x7dd3fc), Color::hex(0x38a3e8));

/// The color in the middle of an icon
fn middle_of(kind: Kind) -> Color {
    let (top, bottom, ..) = page_of(kind);
    let (top, bottom) = if kind == Kind::Dir { FOLDER } else { (Color::hex(top), Color::hex(bottom)) };
    top.mix(bottom, 0.5)
}

/// Draws the picture of a file into a square.
pub fn draw_file(snapshot: &gtk::Snapshot, theme: &Theme, kind: Kind, x: f32, y: f32, size: f32, selected: bool) {
    let selection = theme.color.selection_text;
    snapshot.save();
    snapshot.translate(&graphene::Point::new(x, y));
    snapshot.scale(size / 24.0, size / 24.0);
    // The newer themes have one color for the whole icon, and the background of the list for what is drawn on it
    let on_selection = (selection, theme.color.selection);
    let own = match theme.exact {
        true if selected => Some(on_selection),
        true => Some((theme.kind(kind), theme.color.bg)),
        // The older ones have two, and a selected row may have nearly the same
        false => (selected && middle_of(kind).is_like(theme.color.selection)).then_some(on_selection),
    };
    let fill = |data, top: Color, bottom: Color| {
        let shape = path(data);
        if top == bottom {
            snapshot.append_fill(&shape, gsk::FillRule::Winding, &rgba(top));
            return;
        }
        let stops = [gsk::ColorStop::new(0.0, rgba(top)), gsk::ColorStop::new(1.0, rgba(bottom))];
        let (from, to) = if data == PAGE { (2.0, 22.0) } else { (8.5, 20.5) };
        snapshot.push_fill(&shape, gsk::FillRule::Winding);
        snapshot.append_linear_gradient(&graphene::Rect::new(0.0, 0.0, 24.0, 24.0), &graphene::Point::new(0.0, from), &graphene::Point::new(0.0, to), &stops);
        snapshot.pop();
    };
    if kind == Kind::Dir {
        let (back, top, bottom) = match own {
            Some((color, _)) => (color.mix(if selected { theme.color.selection } else { theme.color.bg }, 0.25), color, color),
            None => (Color::hex(0x5bbcf5), FOLDER.0, FOLDER.1),
        };
        fill(FOLDER_BACK, back, back);
        fill(FOLDER_FRONT, top, bottom);
    } else {
        let (top, bottom, lines, shapes) = page_of(kind);
        let (top, bottom, light) = own.map_or((Color::hex(top), Color::hex(bottom), Color::hex(0xffffff)), |(color, on)| (color, color, on));
        fill(PAGE, top, bottom);
        snapshot.append_fill(&path(FOLD), gsk::FillRule::Winding, &rgba(light).with_alpha(0.5));
        if !lines.is_empty() {
            snapshot.append_stroke(&path(lines), &stroke(1.35), &rgba(light));
        }
        if !shapes.is_empty() {
            fill(shapes, light, light);
        }
    }
    snapshot.restore();
}

// ── A symbol as a widget ──

mod imp {
    use super::*;

    #[derive(Default)]
    pub struct Icon {
        pub data: Cell<&'static str>,
        pub fill: Cell<&'static str>,
        pub size: Cell<i32>,
        pub color: Cell<Option<gdk::RGBA>>,
        /// A file instead of a symbol, and if its row is selected
        pub file: Cell<Option<(Kind, bool)>>,
    }

    #[glib::object_subclass]
    impl ObjectSubclass for Icon {
        const NAME: &'static str = "MarGibIcon";
        type Type = super::Icon;
        type ParentType = gtk::Widget;

        fn class_init(class: &mut Self::Class) {
            class.set_css_name("icon");
            class.set_accessible_role(gtk::AccessibleRole::Presentation);
        }
    }

    impl ObjectImpl for Icon {}

    impl WidgetImpl for Icon {
        fn measure(&self, _: gtk::Orientation, _: i32) -> (i32, i32, i32, i32) {
            (self.size.get(), self.size.get(), -1, -1)
        }

        fn snapshot(&self, snapshot: &gtk::Snapshot) {
            let widget = self.obj();
            let size = self.size.get() as f32;
            if let Some((kind, selected)) = self.file.get() {
                return draw_file(snapshot, &theme_at(&*widget), kind, (widget.width() as f32 - size) / 2.0, (widget.height() as f32 - size) / 2.0, size, selected);
            }
            let color = self.color.get().unwrap_or_else(|| widget.color());
            snapshot.translate(&graphene::Point::new((widget.width() as f32 - size) / 2.0, (widget.height() as f32 - size) / 2.0));
            snapshot.scale(size / 24.0, size / 24.0);
            if !self.fill.get().is_empty() {
                snapshot.append_fill(&path(self.fill.get()), gsk::FillRule::Winding, &color);
            }
            if !self.data.get().is_empty() {
                snapshot.append_stroke(&path(self.data.get()), &stroke(1.7), &color);
            }
        }
    }
}

glib::wrapper! {
    /// A symbol in the color of the text around it, or in a color of its own.
    pub struct Icon(ObjectSubclass<imp::Icon>) @extends gtk::Widget, @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

impl Icon {
    pub fn new(name: &str, size: i32) -> Self {
        let icon: Self = glib::Object::builder().property("valign", gtk::Align::Center).property("halign", gtk::Align::Center).build();
        icon.imp().size.set(size);
        icon.set_symbol(name);
        icon
    }

    pub fn set_symbol(&self, name: &str) {
        let data = SYMBOLS.iter().find(|s| s.0 == name).map_or("", |s| s.1);
        self.imp().data.set(data);
        self.imp().fill.set(HALVES.iter().find(|h| h.0 == name).map_or("", |h| h.1));
        self.queue_draw();
    }

    /// Fills the shape as well, such as the star of a bookmarked folder.
    pub fn set_filled(&self, filled: bool) {
        self.imp().fill.set(if filled { self.imp().data.get() } else { "" });
        self.queue_draw();
    }

    /// Shows the picture of a file instead of a symbol.
    pub fn set_file(&self, kind: Kind, selected: bool) {
        self.imp().file.set(Some((kind, selected)));
        self.queue_draw();
    }

    pub fn file(&self) -> Option<(Kind, bool)> {
        self.imp().file.get()
    }

    pub fn set_color(&self, color: Option<gdk::RGBA>) {
        self.imp().color.set(color);
        self.queue_draw();
    }
}

#[cfg(test)]
pub fn has_symbol(name: &str) -> bool {
    SYMBOLS.iter().any(|s| s.0 == name)
}

/// A small circle in one color, or in several side by side.
pub fn dot(colors: &[gdk::RGBA], size: i32) -> gtk::DrawingArea {
    let colors = colors.to_vec();
    let area = gtk::DrawingArea::builder().content_width(size).content_height(size).valign(gtk::Align::Center).halign(gtk::Align::Center).build();
    area.set_draw_func(move |_, cr, w, h| {
        let (w, h) = (w as f64, h as f64);
        let circle = |cr: &gtk::cairo::Context| cr.arc(w / 2.0, h / 2.0, w.min(h) / 2.0 - 0.75, 0.0, std::f64::consts::TAU);
        let _ = cr.save();
        circle(cr);
        cr.clip();
        for (i, color) in colors.iter().enumerate() {
            let part = w / colors.len() as f64;
            cr.set_source_color(color);
            cr.rectangle(i as f64 * part, 0.0, part, h);
            let _ = cr.fill();
        }
        let _ = cr.restore();
        circle(cr);
        cr.set_source_color(&rgba(theme().color.control));
        cr.set_line_width(1.0);
        let _ = cr.stroke();
    });
    area
}
