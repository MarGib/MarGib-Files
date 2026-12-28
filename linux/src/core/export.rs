//! The list of files of a folder, written into a file.

use crate::Result;
use crate::files::replace_whole;
use crate::folder::Folder;
use crate::names::{date_text, size_text};
use std::path::Path;

/// The form follows the ending of the name: .csv, .md, or plain text for anything else.
pub fn write(folder: &Folder, order: &[u32], to: &Path) -> Result<()> {
    let items = order.iter().map(|i| &folder.items[*i as usize]).filter(|i| !i.is_parent);
    let ending = to.extension().map(|e| e.to_string_lossy().to_lowercase()).unwrap_or_default();
    let size = |i: &crate::folder::Item| if i.size() < 0 { String::new() } else { size_text(i.size()) };
    let mut out = String::new();
    match ending.as_str() {
        "csv" => {
            let quoted = |text: &str| format!("\"{}\"", text.replace('"', "\"\""));
            out += "\u{feff}Name,Ext,SizeBytes,Modified,Path\n"; // the mark makes spreadsheets read it as UTF-8
            for i in items {
                let bytes = if i.size() < 0 { String::new() } else { i.size().to_string() };
                let path = folder.path_of(i);
                out += &format!("{},{},{bytes},{},{}\n", quoted(&folder.name(i)), quoted(folder.extension(i)), date_text(i.modified), quoted(&path.to_string_lossy()));
            }
        }
        "md" => {
            let safe = |text: &str| text.replace('\\', "\\\\").replace('|', "\\|").replace('\n', " ");
            out += "| Name | Ext | Size | Modified |\n|---|---|---:|---|\n";
            for i in items {
                out += &format!("| {} | {} | {} | {} |\n", safe(&folder.name(i)), safe(folder.extension(i)), size(i), date_text(i.modified));
            }
        }
        _ => {
            for i in items {
                out += &format!("{:>10}  {:>16}  {}\n", size(i), date_text(i.modified), folder.name(i));
            }
        }
    }
    replace_whole(to, out.as_bytes())
}
