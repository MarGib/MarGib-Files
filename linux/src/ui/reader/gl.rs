//! Draws an open book with the graphics card. Only here does the program speak with it.

use super::doc::Sheet;
use gtk::prelude::*;
use gtk::gdk;
use std::collections::HashMap;
use std::ffi::{CString, c_char, c_int, c_uint, c_void};

const FRAGMENT_SHADER: c_uint = 0x8b30;
const VERTEX_SHADER: c_uint = 0x8b31;
const COMPILE_STATUS: c_uint = 0x8b81;
const LINK_STATUS: c_uint = 0x8b82;
const TEXTURE_2D: c_uint = 0x0de1;
const TEXTURE0: c_uint = 0x84c0;
const RGBA: c_uint = 0x1908;
const UNSIGNED_BYTE: c_uint = 0x1401;
const LINEAR: c_int = 0x2601;
const CLAMP_TO_EDGE: c_int = 0x812f;
const WRAP_S: c_uint = 0x2802;
const WRAP_T: c_uint = 0x2803;
const MIN_FILTER: c_uint = 0x2801;
const MAG_FILTER: c_uint = 0x2800;
const TRIANGLES: c_uint = 4;
const COLOR_BUFFER: c_uint = 0x4000;

/// Functions of the graphics card. GTK finds them through the same library, which holds them as pointers.
macro_rules! functions {
    ($($own:ident = $name:ident($($kind:ty),*) $(-> $result:ty)?;)*) => {
        #[allow(unsafe_code)]
        #[link(name = "epoxy")]
        unsafe extern "C" {
            $(static $name: unsafe extern "C" fn($($kind),*) $(-> $result)?;)*
        }
        $(
            #[allow(unsafe_code)]
            unsafe fn $own() -> unsafe extern "C" fn($($kind),*) $(-> $result)? {
                // SAFETY: the library sets the pointer before the program begins and changes it only to a faster one
                unsafe { std::ptr::read_volatile(&raw const $name) }
            }
        )*
    };
}

functions! {
    create_shader = epoxy_glCreateShader(c_uint) -> c_uint;
    shader_source = epoxy_glShaderSource(c_uint, c_int, *const *const c_char, *const c_int);
    compile_shader = epoxy_glCompileShader(c_uint);
    get_shader = epoxy_glGetShaderiv(c_uint, c_uint, *mut c_int);
    delete_shader = epoxy_glDeleteShader(c_uint);
    create_program = epoxy_glCreateProgram() -> c_uint;
    attach_shader = epoxy_glAttachShader(c_uint, c_uint);
    link_program = epoxy_glLinkProgram(c_uint);
    get_program = epoxy_glGetProgramiv(c_uint, c_uint, *mut c_int);
    use_program = epoxy_glUseProgram(c_uint);
    delete_program = epoxy_glDeleteProgram(c_uint);
    uniform_location = epoxy_glGetUniformLocation(c_uint, *const c_char) -> c_int;
    uniform1f = epoxy_glUniform1f(c_int, f32);
    uniform2f = epoxy_glUniform2f(c_int, f32, f32);
    uniform3f = epoxy_glUniform3f(c_int, f32, f32, f32);
    uniform1i = epoxy_glUniform1i(c_int, c_int);
    gen_textures = epoxy_glGenTextures(c_int, *mut c_uint);
    delete_textures = epoxy_glDeleteTextures(c_int, *const c_uint);
    active_texture = epoxy_glActiveTexture(c_uint);
    bind_texture = epoxy_glBindTexture(c_uint, c_uint);
    texture_parameter = epoxy_glTexParameteri(c_uint, c_uint, c_int);
    texture_part = epoxy_glTexSubImage2D(c_uint, c_int, c_int, c_int, c_int, c_int, c_uint, c_uint, *const c_void);
    texture_image = epoxy_glTexImage2D(c_uint, c_int, c_int, c_int, c_int, c_int, c_uint, c_uint, *const c_void);
    gen_vertex_arrays = epoxy_glGenVertexArrays(c_int, *mut c_uint);
    delete_vertex_arrays = epoxy_glDeleteVertexArrays(c_int, *const c_uint);
    bind_vertex_array = epoxy_glBindVertexArray(c_uint);
    clear_color = epoxy_glClearColor(f32, f32, f32, f32);
    clear = epoxy_glClear(c_uint);
    draw_arrays = epoxy_glDrawArrays(c_uint, c_int, c_int);
}

/// A value for the shader.
pub enum Value {
    One(f64),
    Two(f64, f64),
    Three([f64; 3]),
    Whole(i32),
}

/// The four that are seen, and those behind the next leaf in both directions. Each is sent once, before it is needed:
/// pages of a large screen take longer to send than a picture of the window may last.
const KEPT: usize = 8;
const SHEETS: [&str; 4] = ["below_left", "below_right", "front", "back"];

pub struct Painter {
    program: c_uint,
    points: c_uint,
    /// Textures and the pages that they hold; the one that was seen last is at the end
    held: Vec<(c_uint, Option<Sheet>)>,
    places: HashMap<&'static str, c_int>,
}

impl Painter {
    /// The context has to be the current one, here and in all the other functions. None when the card cannot do it.
    #[allow(unsafe_code)]
    pub fn new(context: &gdk::GLContext) -> Option<Painter> {
        let head = if context.api() == gdk::GLAPI::GLES { "#version 300 es\nprecision highp float;\nprecision highp int;\n" } else { "#version 150\n" };
        let corners = "void main() { gl_Position = vec4(gl_VertexID == 1 ? 3.0 : -1.0, gl_VertexID == 2 ? 3.0 : -1.0, 0.0, 1.0); }";
        let pages = format!("{}\nout vec4 seen;\nvoid main() {{ seen = book(gl_FragCoord.xy); }}", margib_core::text::resource("page.glsl"));
        // SAFETY: a context is there, all pointers live through the calls, and everything that is made is freed in `free`
        unsafe {
            let program = create_program()();
            for (kind, text) in [(VERTEX_SHADER, corners), (FRAGMENT_SHADER, &pages)] {
                let text = CString::new(format!("{head}{text}")).ok()?;
                let (shader, mut is_ready) = (create_shader()(kind), 0);
                shader_source()(shader, 1, &text.as_ptr(), std::ptr::null());
                compile_shader()(shader);
                get_shader()(shader, COMPILE_STATUS, &mut is_ready);
                attach_shader()(program, shader);
                delete_shader()(shader);
                if is_ready == 0 {
                    delete_program()(program);
                    return None;
                }
            }
            let mut is_ready = 0;
            link_program()(program);
            get_program()(program, LINK_STATUS, &mut is_ready);
            if is_ready == 0 {
                delete_program()(program);
                return None;
            }
            let (mut textures, mut points) = ([0; KEPT], 0);
            gen_vertex_arrays()(1, &mut points);
            gen_textures()(KEPT as c_int, textures.as_mut_ptr());
            use_program()(program);
            for texture in textures {
                bind_texture()(TEXTURE_2D, texture);
                for (what, value) in [(WRAP_S, CLAMP_TO_EDGE), (WRAP_T, CLAMP_TO_EDGE), (MIN_FILTER, LINEAR), (MAG_FILTER, LINEAR)] {
                    texture_parameter()(TEXTURE_2D, what, value);
                }
            }
            for (n, name) in SHEETS.into_iter().enumerate() {
                let name = CString::new(name).ok()?;
                uniform1i()(uniform_location()(program, name.as_ptr()), n as c_int);
            }
            Some(Painter { program, points, held: textures.map(|t| (t, None)).into(), places: HashMap::new() })
        }
    }

    fn place(&self, sheet: &Sheet) -> Option<usize> {
        self.held.iter().position(|(_, held)| held.as_ref().is_some_and(|held| std::ptr::eq(held.bytes.as_ref(), sheet.bytes.as_ref())))
    }

    /// Binds the texture that holds a page, and tells whether the page had to be sent.
    #[allow(unsafe_code)]
    fn hold(&mut self, sheet: &Sheet) -> bool {
        let found = self.place(sheet);
        let (texture, held) = self.held.remove(found.unwrap_or(0));
        self.held.push((texture, held));
        // SAFETY: the context is the current one, and each picture has four bytes for every one of its points
        unsafe {
            bind_texture()(TEXTURE_2D, texture);
            if found.is_none() && sheet.bytes.len() >= sheet.width as usize * sheet.height as usize * 4 {
                let (held, points) = (&mut self.held[KEPT - 1].1, sheet.bytes.as_ref().as_ptr().cast());
                // Most pages have the same size, and the card takes them into the memory that is there
                if held.as_ref().is_some_and(|held| (held.width, held.height) == (sheet.width, sheet.height)) {
                    texture_part()(TEXTURE_2D, 0, 0, 0, sheet.width, sheet.height, RGBA, UNSIGNED_BYTE, points);
                } else {
                    texture_image()(TEXTURE_2D, 0, RGBA as c_int, sheet.width, sheet.height, 0, RGBA, UNSIGNED_BYTE, points);
                }
                *held = Some(sheet.clone());
            }
        }
        found.is_none()
    }

    /// Sends one of the pages that may come next, when all that are seen were there. True when there was one to send.
    pub fn prepare(&mut self, next: &[Sheet]) -> bool {
        next.iter().find(|sheet| self.place(sheet).is_none()).is_some_and(|sheet| self.hold(sheet))
    }

    /// The four pages: left and right below, and both sides of the one that turns. Tells whether the card had them already.
    #[allow(unsafe_code)]
    pub fn draw(&mut self, sheets: [&Sheet; 4], values: &[(&'static str, Value)]) -> bool {
        let mut had_all = true;
        // SAFETY: as above
        unsafe {
            clear_color()(0.0, 0.0, 0.0, 0.0);
            clear()(COLOR_BUFFER);
            use_program()(self.program);
            bind_vertex_array()(self.points);
            for (n, sheet) in sheets.into_iter().enumerate() {
                active_texture()(TEXTURE0 + n as c_uint);
                had_all &= !self.hold(sheet);
            }
            for (name, value) in values {
                let place = *self.places.entry(name).or_insert_with(|| CString::new(*name).map_or(-1, |n| uniform_location()(self.program, n.as_ptr())));
                match value {
                    Value::One(a) => uniform1f()(place, *a as f32),
                    Value::Two(a, b) => uniform2f()(place, *a as f32, *b as f32),
                    Value::Three([a, b, c]) => uniform3f()(place, *a as f32, *b as f32, *c as f32),
                    Value::Whole(n) => uniform1i()(place, *n),
                }
            }
            draw_arrays()(TRIANGLES, 0, 3);
            bind_vertex_array()(0);
            use_program()(0);
            active_texture()(TEXTURE0);
        }
        had_all
    }

    #[allow(unsafe_code)]
    pub fn free(self) {
        // SAFETY: the context in which they were made is the current one
        unsafe {
            self.held.iter().for_each(|(texture, _)| delete_textures()(1, texture));
            delete_vertex_arrays()(1, &self.points);
            delete_program()(self.program);
        }
    }
}
