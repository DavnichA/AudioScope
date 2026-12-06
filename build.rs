use std::{env,fs,path::PathBuf,process::Command};
fn main(){
 println!("cargo:rerun-if-changed=assets/AudioScope.ico");
 if env::var("CARGO_CFG_TARGET_OS").as_deref()!=Ok("windows"){return;}
 let root=PathBuf::from(env::var_os("CARGO_MANIFEST_DIR").unwrap());
 let out=PathBuf::from(env::var_os("OUT_DIR").unwrap());
 let icon=root.join("assets/AudioScope.ico").to_string_lossy().replace('\\',"/");
 let resource=format!(r#"1 ICON "{icon}"
1 VERSIONINFO
FILEVERSION 0,3,2,0
PRODUCTVERSION 0,3,2,0
FILETYPE 1
BEGIN
 BLOCK "StringFileInfo"
 BEGIN
  BLOCK "040904b0"
  BEGIN
   VALUE "ProductName", "AudioScope\0"
   VALUE "FileDescription", "AudioScope audio analyser\0"
   VALUE "FileVersion", "0.3.2\0"
   VALUE "ProductVersion", "0.3.2\0"
   VALUE "OriginalFilename", "audioscope.exe\0"
  END
 END
 BLOCK "VarFileInfo"
 BEGIN
  VALUE "Translation", 0x409, 1200
 END
END
"#);
 let rc=out.join("app.rc");fs::write(&rc,resource).unwrap();
 let gnu=env::var("CARGO_CFG_TARGET_ENV").as_deref()==Ok("gnu");
 let binary=out.join(if gnu{"app.o"}else{"app.res"});
 let status=if gnu{Command::new("x86_64-w64-mingw32-windres").arg(&rc).args(["-O","coff","-o"]).arg(&binary).status()}else{Command::new("rc.exe").args(["/nologo","/fo"]).arg(&binary).arg(&rc).status()}.expect("Windows resource compiler is required");
 assert!(status.success(),"Windows resource compilation failed");
 println!("cargo:rustc-link-arg={}",binary.display());
}
