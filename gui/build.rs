fn main() {
    println!("cargo:rerun-if-changed=../src/HopRelay");
    println!("cargo:rerun-if-changed=assets/icons/hoprelay.ico");
    println!("cargo:rerun-if-changed=assets/icons/hoprelay.png");
    slint_build::compile("ui/app.slint").expect("Slint compilation failed");

    #[cfg(windows)]
    {
        let mut res = winresource::WindowsResource::new();
        res.set_icon("assets/icons/hoprelay.ico")
            .set("ProductName", "HopRelay")
            .set("FileDescription", "HopRelay");
        res.compile().expect("Windows resource compilation failed");
    }
}
