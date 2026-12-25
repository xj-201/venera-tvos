import Foundation

/// Renders the LAN companion mobile web page served at `GET /`.
///
/// The generated markup intentionally keeps the existing phone-facing DOM contract:
/// `sourceSelect` / `targetURL` / `rawCookie` / `localStorageInput`, the index
/// installer, and the `.js` file upload controls all keep their element IDs, form
/// field names, and `/api/...` fetch URLs used by the mobile browser flow.
///
/// Every value interpolated into HTML (token, source key/name, login website, cookie
/// field names, index URL) is passed through ``htmlEscape(_:)``. Index entry names and
/// descriptions fetched from `/api/index/fetch` are inserted by the embedded script
/// through `textContent`, never through HTML parsing.
enum LANCompanionPageRenderer {

    /// Renders the companion page for the active session.
    static func render(
        token: String,
        sources: [ComicSourceDescriptor],
        targetSourceKey: String?,
        indexURL: String = ComicSourceIndexParser.defaultIndexURL
    ) -> String {
        let escapedToken = htmlEscape(token)
        let optionsHTML = sources.map { source in
            let selected = (source.key == targetSourceKey) ? " selected" : ""
            let website = htmlEscape(source.account?.loginWebsite ?? "")
            let fields = htmlEscape((source.account?.cookieFields ?? []).joined(separator: ","))
            let supportsValidate = (source.account?.supportsCookieValidation == true) ? "1" : "0"
            return """
            <option value="\(htmlEscape(source.key))" data-url="\(website)" data-fields="\(fields)" data-validate="\(supportsValidate)"\(selected)>\(htmlEscape(source.name)) (\(htmlEscape(source.key)))</option>
            """
        }.joined(separator: "\n")

        return """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1" />
          <title>Venera tvOS 局域网助手</title>
          <style>
            :root { color-scheme: light dark; --bg: #0f1115; --card: #191d24; --border: #2c3340; --text: #f3f5f8; --muted: #98a2b3; --accent: #3b82f6; --ok: #10b981; --err: #ef4444; }
            @media (prefers-color-scheme: light) { :root { --bg: #f4f6fa; --card: #ffffff; --border: #d0d7de; --text: #111827; --muted: #4b5563; --accent: #2563eb; } }
            * { box-sizing: border-box; }
            body { margin: 0; padding: 16px; font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; background: var(--bg); color: var(--text); line-height: 1.5; }
            .wrap { max-width: 680px; margin: 0 auto; display: grid; gap: 16px; }
            .card { background: var(--card); border: 1px solid var(--border); border-radius: 16px; padding: 18px; }
            h1 { margin: 0 0 4px; font-size: 20px; }
            h2 { margin: 0 0 12px; font-size: 16px; }
            p.sub { margin: 0; color: var(--muted); font-size: 13px; }
            label { display: block; font-size: 13px; font-weight: 600; margin: 12px 0 6px; }
            select, input[type="text"], input[type="url"], textarea { width: 100%; padding: 10px 12px; border-radius: 10px; border: 1px solid var(--border); background: transparent; color: inherit; font-size: 14px; font-family: inherit; }
            textarea { min-height: 96px; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12px; }
            .btn { margin-top: 14px; width: 100%; padding: 12px 16px; border: 0; border-radius: 12px; background: var(--accent); color: #fff; font-size: 15px; font-weight: 600; cursor: pointer; }
            .btn-secondary { background: transparent; border: 1px solid var(--border); color: inherit; margin-top: 8px; }
            .status { margin-top: 12px; padding: 10px 12px; border-radius: 10px; font-size: 13px; display: none; }
            .status.ok { display: block; background: rgba(16,185,129,.15); color: var(--ok); }
            .status.err { display: block; background: rgba(239,68,68,.15); color: var(--err); }
            .hint { font-size: 12px; color: var(--muted); margin-top: 6px; }
            code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12px; }
          </style>
        </head>
        <body>
          <div class="wrap">
            <div class="card">
              <h1>Venera tvOS 局域网助手</h1>
              <p class="sub">导入漫画源账号 Cookie / Session，或直接向 Apple TV 上传 .js 漫画源文件。</p>
            </div>

            <div class="card">
              <h2>1. 导入漫画源 Cookie / Session</h2>
              <label for="sourceSelect">选择漫画源</label>
              <select id="sourceSelect">
                \(optionsHTML)
              </select>
              <div id="loginLinkHint" class="hint"></div>

              <label for="targetURL">目标网址 (可选，用于匹配 Cookie 域名)</label>
              <input id="targetURL" type="url" placeholder="https://example.com" />

              <div id="cookieFieldsBox" style="display:none;"></div>

              <label for="rawCookie">Cookie 字符串或 Cookie JSON 数组</label>
              <textarea id="rawCookie" placeholder="session=abc; token=xyz  或  [{&quot;name&quot;:&quot;token&quot;,&quot;value&quot;:&quot;...&quot;,&quot;domain&quot;:&quot;.example.com&quot;}]"></textarea>

              <label for="localStorageInput">localStorage JSON (可选)</label>
              <textarea id="localStorageInput" placeholder="{&quot;token&quot;:&quot;...&quot;}"></textarea>
              <p class="hint">提示：浏览器控制台可执行 <code>copy(JSON.stringify(localStorage))</code> 复制。</p>

              <button class="btn" onclick="submitSession()">发送到 Apple TV</button>
              <div id="sessionStatus" class="status"></div>
            </div>

            <div class="card">
              <h2>2. 从漫画源仓库 (index.json) 安装</h2>
              <label for="indexURL">源列表索引 URL（默认 Venera 官方源库）</label>
              <input id="indexURL" type="url" value="\(htmlEscape(indexURL))" />
              <button class="btn" onclick="fetchIndexFromURL()">拉取源列表</button>
              <div id="indexStatus" class="status"></div>
              <div id="indexList" style="margin-top:12px; display:grid; gap:10px;"></div>
            </div>

            <div class="card">
              <h2>3. 上传单个 .js 漫画源文件</h2>
              <p class="hint">仅支持单个 <code>.js</code> 漫画源源码（若您复制的是 <code>index.json</code> 列表，也可直接粘贴在下方，系统会自动解析为安装列表）。</p>
              <label for="jsFile">选择本地 .js 文件</label>
              <input id="jsFile" type="file" accept=".js,text/javascript,application/javascript" onchange="readJSFile(this)" />

              <label for="jsFileName">文件名</label>
              <input id="jsFileName" type="text" placeholder="my_source.js" />

              <label for="jsScript">或粘贴 JavaScript 源码</label>
              <textarea id="jsScript" placeholder="class MySource extends ComicSource { ... }"></textarea>

              <button class="btn" onclick="submitSource()">上传并安装到 Apple TV</button>
              <div id="sourceStatus" class="status"></div>
            </div>

            <div class="card">
              <h2>4. 本地书架备份（导出 / 导入）</h2>
              <p class="hint">导出「本地书架」中每个漫画源文件夹的漫画 ID 列表（不含标题与封面），保存为 JSON 文件；导入可合并或替换现有本地书架，恢复后会自动从漫画源补全标题与封面。</p>
              <button class="btn" onclick="exportLocalBookshelf()">导出本地书架到手机</button>
              <div id="bookshelfExportStatus" class="status"></div>

              <label for="bookshelfBackupFile">选择备份 JSON 文件</label>
              <input id="bookshelfBackupFile" type="file" accept=".json,application/json" />
              <label style="display:flex;align-items:center;gap:8px;font-weight:500;">
                <input id="bookshelfReplaceExisting" type="checkbox" style="width:auto;" />
                替换现有本地书架（不勾选则合并）
              </label>
              <button class="btn" onclick="importLocalBookshelf()">导入到 Apple TV</button>
              <div id="bookshelfImportStatus" class="status"></div>
            </div>
          </div>

          <script>
            const TOKEN = "\(escapedToken)";
            const sourceSelect = document.getElementById("sourceSelect");
            const targetURLInput = document.getElementById("targetURL");
            const loginLinkHint = document.getElementById("loginLinkHint");
            const cookieFieldsBox = document.getElementById("cookieFieldsBox");

            function syncSelectedSource() {
              const opt = sourceSelect.options[sourceSelect.selectedIndex];
              if (!opt) return;
              const loginURL = opt.getAttribute("data-url") || "";
              targetURLInput.value = loginURL;
              loginLinkHint.textContent = "";
              if (/^https?:\\/\\//i.test(loginURL)) {
                loginLinkHint.appendChild(document.createTextNode("登录地址："));
                const link = document.createElement("a");
                link.href = loginURL;
                link.target = "_blank";
                link.rel = "noopener noreferrer";
                link.textContent = loginURL;
                loginLinkHint.appendChild(link);
              }
              const fieldsRaw = opt.getAttribute("data-fields") || "";
              const validate = opt.getAttribute("data-validate") === "1";
              cookieFieldsBox.innerHTML = "";
              if (validate && fieldsRaw) {
                cookieFieldsBox.style.display = "block";
                fieldsRaw.split(",").forEach((name, idx) => {
                  const lbl = document.createElement("label");
                  lbl.textContent = "Cookie 字段: " + name;
                  const inp = document.createElement("input");
                  inp.type = "text";
                  inp.dataset.cookieFieldIndex = String(idx);
                  inp.placeholder = name;
                  cookieFieldsBox.appendChild(lbl);
                  cookieFieldsBox.appendChild(inp);
                });
              } else {
                cookieFieldsBox.style.display = "none";
              }
            }
            sourceSelect.addEventListener("change", syncSelectedSource);
            syncSelectedSource();

            function showStatus(id, ok, text) {
              const el = document.getElementById(id);
              el.className = "status " + (ok ? "ok" : "err");
              el.textContent = text;
            }

            async function refreshSourceSelect(selectKey) {
              try {
                const res = await fetch("/api/sources?token=" + encodeURIComponent(TOKEN));
                const json = await res.json();
                if (!res.ok || !json.ok || !Array.isArray(json.sources)) return;
                const previous = selectKey || sourceSelect.value;
                sourceSelect.innerHTML = "";
                json.sources.forEach(s => {
                  const opt = document.createElement("option");
                  opt.value = s.key;
                  opt.textContent = s.name + " (" + s.key + ")";
                  opt.setAttribute("data-url", s.loginWebsite || "");
                  opt.setAttribute("data-fields", (s.cookieFields || []).join(","));
                  opt.setAttribute("data-validate", s.supportsCookieValidation ? "1" : "0");
                  if (s.key === previous) opt.selected = true;
                  sourceSelect.appendChild(opt);
                });
                syncSelectedSource();
              } catch (_) {}
            }

            async function submitSession() {
              const sourceKey = sourceSelect.value;
              if (!sourceKey) {
                showStatus("sessionStatus", false, "请先选择一个已安装的漫画源。");
                return;
              }
              const fieldInputs = cookieFieldsBox.querySelectorAll("input[data-cookie-field-index]");
              const cookieValues = Array.from(fieldInputs).map(i => i.value.trim()).filter(Boolean);
              const payload = {
                token: TOKEN,
                sourceKey: sourceKey,
                targetURL: targetURLInput.value.trim() || null,
                rawCookieHeader: document.getElementById("rawCookie").value.trim() || null,
                localStorageJSON: document.getElementById("localStorageInput").value.trim() || null,
                cookieValues: cookieValues.length === fieldInputs.length && fieldInputs.length > 0 ? cookieValues : null
              };
              try {
                const res = await fetch("/api/session?token=" + encodeURIComponent(TOKEN), {
                  method: "POST",
                  headers: { "Content-Type": "application/json", "X-Companion-Token": TOKEN },
                  body: JSON.stringify(payload)
                });
                const json = await res.json();
                showStatus("sessionStatus", res.ok && json.ok, json.message || json.error || "完成");
              } catch (e) {
                showStatus("sessionStatus", false, String(e));
              }
            }

            async function fetchIndexFromURL(inlineJSON) {
              const indexURL = document.getElementById("indexURL").value.trim();
              showStatus("indexStatus", true, "正在加载漫画源列表…");
              try {
                const res = await fetch("/api/index/fetch?token=" + encodeURIComponent(TOKEN), {
                  method: "POST",
                  headers: { "Content-Type": "application/json", "X-Companion-Token": TOKEN },
                  body: JSON.stringify({
                    token: TOKEN,
                    indexURL: indexURL || null,
                    indexJSON: inlineJSON || null
                  })
                });
                const json = await res.json();
                if (!res.ok || !json.ok) {
                  showStatus("indexStatus", false, json.error || "拉取源列表失败");
                  return;
                }
                renderIndexEntries(json.entries || []);
                showStatus("indexStatus", true, "已加载 " + (json.entries || []).length + " 个漫画源，点击即可安装到 Apple TV。");
              } catch (e) {
                showStatus("indexStatus", false, String(e));
              }
            }

            function renderIndexEntries(entries) {
              const container = document.getElementById("indexList");
              container.innerHTML = "";
              entries.forEach(entry => {
                const row = document.createElement("div");
                row.style.cssText = "border:1px solid var(--border);border-radius:12px;padding:12px;display:flex;justify-content:space-between;align-items:center;gap:12px;";

                const info = document.createElement("div");
                info.style.cssText = "min-width:0;flex:1;";

                const title = document.createElement("div");
                title.style.cssText = "font-weight:600;font-size:14px;";
                title.textContent = entry.name + (entry.version ? " (v" + entry.version + ")" : "");
                info.appendChild(title);

                if (entry.description) {
                  const desc = document.createElement("div");
                  desc.className = "hint";
                  desc.textContent = entry.description;
                  info.appendChild(desc);
                }

                const btn = document.createElement("button");
                btn.className = "btn";
                btn.style.cssText = "width:auto;margin-top:0;padding:8px 14px;font-size:13px;flex-shrink:0;";
                btn.textContent = entry.installed ? "重新安装" : "安装";
                btn.onclick = async () => {
                  btn.disabled = true;
                  btn.textContent = "安装中…";
                  try {
                    const res = await fetch("/api/source/url?token=" + encodeURIComponent(TOKEN), {
                      method: "POST",
                      headers: { "Content-Type": "application/json", "X-Companion-Token": TOKEN },
                      body: JSON.stringify({
                        token: TOKEN,
                        url: entry.downloadURL,
                        fileName: entry.fileName || null
                      })
                    });
                    const json = await res.json();
                    if (res.ok && json.ok) {
                      btn.textContent = "已安装";
                      showStatus("indexStatus", true, json.message || "安装成功");
                      await refreshSourceSelect(json.sourceKey);
                    } else {
                      btn.textContent = "重试";
                      showStatus("indexStatus", false, json.error || "安装失败");
                    }
                  } catch (e) {
                    btn.textContent = "重试";
                    showStatus("indexStatus", false, String(e));
                  } finally {
                    btn.disabled = false;
                  }
                };

                row.appendChild(info);
                row.appendChild(btn);
                container.appendChild(row);
              });
            }

            function readJSFile(input) {
              const file = input.files && input.files[0];
              if (!file) return;
              document.getElementById("jsFileName").value = file.name;
              const reader = new FileReader();
              reader.onload = () => {
                document.getElementById("jsScript").value = String(reader.result || "");
              };
              reader.readAsText(file);
            }

            async function submitSource() {
              const fileName = document.getElementById("jsFileName").value.trim() || "uploaded_source.js";
              const script = document.getElementById("jsScript").value;
              const trimmed = script.trim();
              if (!trimmed) {
                showStatus("sourceStatus", false, "请先选择或粘贴 .js 漫画源内容。");
                return;
              }
              if (trimmed.startsWith("[") || trimmed.startsWith("{")) {
                await fetchIndexFromURL(trimmed);
                showStatus("sourceStatus", true, "检测到您粘贴的是 index.json 索引，已为您在上方「从漫画源仓库安装」区域解析出源列表。");
                return;
              }
              try {
                const res = await fetch("/api/source?token=" + encodeURIComponent(TOKEN), {
                  method: "POST",
                  headers: { "Content-Type": "application/json", "X-Companion-Token": TOKEN },
                  body: JSON.stringify({ token: TOKEN, fileName, script })
                });
                const json = await res.json();
                showStatus("sourceStatus", res.ok && json.ok, json.message || json.error || "上传完成");
                if (res.ok && json.ok) {
                  await refreshSourceSelect(json.sourceKey);
                }
              } catch (e) {
                showStatus("sourceStatus", false, String(e));
              }
            }

            async function exportLocalBookshelf() {
              showStatus("bookshelfExportStatus", true, "正在导出…");
              try {
                const res = await fetch("/api/local-bookshelf/export?token=" + encodeURIComponent(TOKEN));
                const text = await res.text();
                if (!res.ok) {
                  let message = "导出失败";
                  try { message = JSON.parse(text).error || message; } catch (_) {}
                  showStatus("bookshelfExportStatus", false, message);
                  return;
                }
                const backup = JSON.parse(text);
                const folders = Array.isArray(backup.folders) ? backup.folders : [];
                const comicCount = folders.reduce((sum, f) => sum + (Array.isArray(f.ids) ? f.ids.length : 0), 0);
                const blob = new Blob([text], { type: "application/json" });
                const url = URL.createObjectURL(blob);
                const link = document.createElement("a");
                const stamp = new Date().toISOString().replace(/[:T]/g, "-").slice(0, 19);
                link.href = url;
                link.download = "venera-local-bookshelf-" + stamp + ".json";
                document.body.appendChild(link);
                link.click();
                document.body.removeChild(link);
                setTimeout(() => URL.revokeObjectURL(url), 1000);
                showStatus("bookshelfExportStatus", true, "已导出 " + folders.length + " 个文件夹、" + comicCount + " 本漫画。");
              } catch (e) {
                showStatus("bookshelfExportStatus", false, String(e));
              }
            }

            async function importLocalBookshelf() {
              const fileInput = document.getElementById("bookshelfBackupFile");
              const file = fileInput.files && fileInput.files[0];
              if (!file) {
                showStatus("bookshelfImportStatus", false, "请先选择备份 JSON 文件。");
                return;
              }
              let parsed;
              try {
                parsed = JSON.parse(await file.text());
              } catch (e) {
                showStatus("bookshelfImportStatus", false, "文件不是有效的 JSON。");
                return;
              }
              const replace = document.getElementById("bookshelfReplaceExisting").checked;
              if (replace && !confirm("确定要使用备份替换现有本地书架吗？现有收藏会被移除。")) return;
              try {
                const res = await fetch("/api/local-bookshelf/import?token=" + encodeURIComponent(TOKEN), {
                  method: "POST",
                  headers: { "Content-Type": "application/json", "X-Companion-Token": TOKEN },
                  body: JSON.stringify({ token: TOKEN, replace, backup: parsed })
                });
                const json = await res.json();
                showStatus("bookshelfImportStatus", res.ok && json.ok, json.message || json.error || "完成");
              } catch (e) {
                showStatus("bookshelfImportStatus", false, String(e));
              }
            }
          </script>
        </body>
        </html>
        """
    }

    static func htmlEscape(_ string: String) -> String {
        string
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}
