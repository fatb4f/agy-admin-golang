#!/usr/bin/env -S cargo +nightly -Zscript
---
[package]
name = "weaver_resolve_and_check"
version = "0.1.0"
edition = "2024"

[dependencies]
serde = { version = "1.0", features = ["derive"] }
serde_json = "1.0"
---
// scripts/weaver_resolve_and_check.rs
//
// RFC 3502 `cargo +nightly -Zscript` bridge matching `contracts/common`
// (#WeaverBridgeRequest / #WeaverBridgeResponse). Runs the Weaver V2 pipeline:
//   1. `weaver registry check --v2`    (validates model + Rego policies)
//   2. `weaver registry package --v2`  (replaces deprecated `weaver registry resolve`)
//   3. `weaver registry generate --v2` (positional `<TARGET> <OUTPUT>`, no `-o`)

use serde::{Deserialize, Serialize};
use std::io::{self, Read};
use std::path::Path;
use std::process::{Command, Output};

fn default_true() -> bool {
    true
}

#[derive(Debug, Deserialize)]
struct WeaverBridgeRequest {
    registry_dir: String,
    package_out_dir: String,
    #[serde(default)]
    policy_dirs: Vec<String>,
    #[serde(default)]
    templates: Vec<TemplateTarget>,
    #[serde(default)]
    weaver_bin: Option<String>,
    #[serde(default)]
    resolved_registry_uri: Option<String>,
    #[serde(default = "default_true")]
    include_unreferenced: bool,
    #[serde(default)]
    generate_from_package: bool,
    #[serde(default)]
    skip_package: bool,
}

#[derive(Debug, Deserialize)]
struct TemplateTarget {
    name: String,
    template_dir: String,
    output_dir: String,
    target: String,
}

#[derive(Debug, Serialize)]
struct StepResult {
    step: String,
    ok: bool,
    exit_code: Option<i32>,
    stdout: String,
    stderr: String,
}

#[derive(Debug, Serialize)]
struct WeaverBridgeResponse {
    ok: bool,
    package_out_dir: String,
    steps: Vec<StepResult>,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<String>,
}

fn run_cmd(step: &str, bin: &str, args: &[String]) -> StepResult {
    match Command::new(bin).args(args).output() {
        Ok(Output {
            status,
            stdout,
            stderr,
        }) => StepResult {
            step: step.to_string(),
            ok: status.success(),
            exit_code: status.code(),
            stdout: String::from_utf8_lossy(&stdout).into_owned(),
            stderr: String::from_utf8_lossy(&stderr).into_owned(),
        },
        Err(e) => StepResult {
            step: step.to_string(),
            ok: false,
            exit_code: None,
            stdout: String::new(),
            stderr: format!("failed to execute `{bin}`: {e}"),
        },
    }
}

fn emit(resp: &WeaverBridgeResponse) {
    let json = serde_json::to_string_pretty(resp).expect("serialize WeaverBridgeResponse");
    println!("{json}");
}

fn fail(package_out_dir: String, steps: Vec<StepResult>, msg: impl Into<String>) -> ! {
    emit(&WeaverBridgeResponse {
        ok: false,
        package_out_dir,
        steps,
        error: Some(msg.into()),
    });
    std::process::exit(1);
}

fn main() {
    let mut input = String::new();
    if let Err(e) = io::stdin().read_to_string(&mut input) {
        fail(String::new(), vec![], format!("failed to read stdin: {e}"));
    }

    let req: WeaverBridgeRequest = match serde_json::from_str(&input) {
        Ok(r) => r,
        Err(e) => fail(
            String::new(),
            vec![],
            format!("invalid #WeaverBridgeRequest JSON: {e}"),
        ),
    };

    let bin = req
        .weaver_bin
        .clone()
        .or_else(|| std::env::var("WEAVER_BIN").ok())
        .unwrap_or_else(|| "weaver".to_string());
    let mut steps = Vec::new();

    // 1. Check V2 registry & Rego policies
    let mut check_args = vec![
        "registry".into(),
        "check".into(),
        "--v2".into(),
        "-r".into(),
        req.registry_dir.clone(),
        "--diagnostic-format".into(),
        "json".into(),
    ];
    for p in &req.policy_dirs {
        check_args.push("-p".into());
        check_args.push(p.clone());
    }
    let check_res = run_cmd("check", &bin, &check_args);
    let check_ok = check_res.ok;
    steps.push(check_res);
    if !check_ok {
        fail(
            req.package_out_dir,
            steps,
            "weaver registry check --v2 failed",
        );
    }

    // 2. Package V2 resolved registry (replaces deprecated `weaver registry resolve`)
    let generate_source = if req.skip_package {
        req.registry_dir.clone()
    } else {
        let resolved_uri = req
            .resolved_registry_uri
            .as_deref()
            .unwrap_or("resolved.yaml");
        let mut pkg_args = vec![
            "registry".into(),
            "package".into(),
            "--v2".into(),
            "-r".into(),
            req.registry_dir.clone(),
            "-o".into(),
            req.package_out_dir.clone(),
            "--resolved-registry-uri".into(),
            resolved_uri.into(),
        ];
        if req.include_unreferenced {
            pkg_args.push("--include-unreferenced".into());
        }
        let pkg_res = run_cmd("package", &bin, &pkg_args);
        let pkg_ok = pkg_res.ok;
        steps.push(pkg_res);
        if !pkg_ok {
            fail(
                req.package_out_dir,
                steps,
                "weaver registry package --v2 failed",
            );
        }
        if req.generate_from_package {
            req.package_out_dir.clone()
        } else {
            // Default to the local source model so unpublished -dev/-unreleased
            // dependency schema_urls do not 404 after `package` strips registry_path.
            req.registry_dir.clone()
        }
    };

    // 3. Project materialized V2 schema (positional <TARGET> <OUTPUT>, no `-o`)
    for target in &req.templates {
        if !Path::new(&target.template_dir).exists() {
            steps.push(StepResult {
                step: format!("generate:{}", target.name),
                ok: false,
                exit_code: None,
                stdout: String::new(),
                stderr: format!("template_dir does not exist: {}", target.template_dir),
            });
            fail(
                req.package_out_dir,
                steps,
                format!("missing template_dir for {}", target.name),
            );
        }

        let mut gen_args = vec![
            "registry".into(),
            "generate".into(),
            "--v2".into(),
            "-r".into(),
            generate_source.clone(),
            "-t".into(),
            target.template_dir.clone(),
        ];
        if req.include_unreferenced {
            gen_args.push("--include-unreferenced".into());
        }
        gen_args.push(target.target.clone());
        gen_args.push(target.output_dir.clone());

        let gen_res = run_cmd(&format!("generate:{}", target.name), &bin, &gen_args);
        let gen_ok = gen_res.ok;
        steps.push(gen_res);
        if !gen_ok {
            fail(
                req.package_out_dir,
                steps,
                format!("weaver registry generate --v2 failed for {}", target.name),
            );
        }
    }

    emit(&WeaverBridgeResponse {
        ok: true,
        package_out_dir: req.package_out_dir,
        steps,
        error: None,
    });
}
