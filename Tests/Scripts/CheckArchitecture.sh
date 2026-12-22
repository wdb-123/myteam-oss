#!/usr/bin/env bash
# SwiftPM checks target cycles. Check imports inside the shared targets as well.
set -euo pipefail
cd "$(dirname "$0")/../.."
find Sources -type f -name '*.swift' -print0 | xargs -0 awk '
    /(^|[[:space:]])import[[:space:]]/ {
        for (i = 1; i < NF; i++) {
            if ($i ~ /^\/\//) break
            if ($i != "import") continue
            module = $(i + 1)
            split(module, parts, /[.;]/)
            module = parts[1]
            ui = module ~ /^(SwiftUI|AppKit)$/
            sql = module ~ /^(SQLite3|MyteamSQLite)$/
            feature = FILENAME ~ /^Sources\/Myteam[^\/]+\// && FILENAME !~ /^Sources\/Myteam(App|Core|Memory|SQLite)\//
            appLogic = FILENAME ~ /^Sources\/MyteamApp\/(Application\/|Navigation\/|DemoStore.swift$)/
            if ((module == "MyteamFixtures" && FILENAME !~ /^Sources\/MyteamApp\/Diagnostics\//) ||
                (feature && (ui || sql || (module ~ /^Myteam/ && module != "MyteamCore"))) ||
                (FILENAME ~ /^Sources\/MyteamApp\// && sql) ||
                (FILENAME ~ /^Sources\/MyteamCore\// && (ui || (module ~ /^Myteam/ && module !~ /^Myteam(SQLite|Unzst)$/))) ||
                (FILENAME ~ /^Sources\/MyteamSQLite\// && ui) ||
                ((appLogic || FILENAME ~ /^Sources\/MyteamCore\/Projects\//) && (ui || sql))) {
                print FILENAME ":" FNR ": unexpected dependency on " module
                failed = 1
            }
            break
        }
    }
    END { exit failed }
'
echo '[x] 模块依赖检查'
