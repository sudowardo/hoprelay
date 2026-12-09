fn main() {
    println!("cargo:rerun-if-changed=../src/HopRelay");
    slint_build::compile("ui/app.slint").expect("Slint compilation failed");
}
