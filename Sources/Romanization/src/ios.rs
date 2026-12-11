use serde::Deserialize;
use std::{ptr, slice};

use crate::{Line, Options, romanize_lines};

#[derive(Deserialize)]
struct Request {
    lines: Vec<Line>,
    options: Options,
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn lyssna_romanize(
    input: *const u8,
    length: usize,
    output_length: *mut usize,
) -> *mut u8 {
    if input.is_null() || output_length.is_null() || length > 16 * 1024 * 1024 {
        return ptr::null_mut();
    }
    let input = unsafe { slice::from_raw_parts(input, length) };
    let result = std::panic::catch_unwind(|| {
        let request: Request = serde_json::from_slice(input).ok()?;
        serde_json::to_vec(&romanize_lines(&request.lines, request.options)).ok()
    });
    let Ok(Some(output)) = result else {
        return ptr::null_mut();
    };
    unsafe { *output_length = output.len() };
    Box::into_raw(output.into_boxed_slice()) as *mut u8
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn lyssna_romanization_free(output: *mut u8, length: usize) {
    if !output.is_null() {
        unsafe { drop(Box::from_raw(ptr::slice_from_raw_parts_mut(output, length))) };
    }
}
