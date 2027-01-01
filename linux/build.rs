//! Puts texts, styles and pictures into one compressed block inside the program, and makes the program smaller.

fn main() {
    // The places that the system corrects at the start are written in short
    println!("cargo:rustc-link-arg-bins=-Wl,-z,pack-relative-relocs");
    let mut list = String::from("<gresources><gresource prefix=\"/io/github/margib/MarGibFiles\">\n");
    for (folder, inside, ending) in
        [("Languages", "", "strings"), ("Help", "help/", "txt"), ("data/resources", "", ""), ("../shared/reader/hyphens", "hyphens/", "txt"), ("../shared/reader", "", "glsl")]
    {
        println!("cargo:rerun-if-changed={folder}");
        let Ok(files) = std::fs::read_dir(folder) else { continue };
        let mut names: Vec<_> = files.flatten().map(|f| f.file_name().into_string().unwrap()).filter(|n| n.ends_with(ending)).collect();
        names.sort();
        for name in names {
            list += &format!("<file alias=\"{inside}{name}\" compressed=\"true\">{folder}/{name}</file>\n");
        }
    }
    list += "</gresource></gresources>\n";
    let out = std::env::var("OUT_DIR").unwrap();
    std::fs::write(format!("{out}/resources.xml"), list).unwrap();
    glib_build_tools::compile_resources(&["."], &format!("{out}/resources.xml"), "margib.gresource");
}
