//
//  HeyMateMCPServer.swift
//  HeyMate
//
//  Lets a spawned agent reach back into HeyMate.
//
//  A headless CLI can already read and write the workspace folder. What it
//  cannot do is point at something on the user's screen, say a sentence out
//  loud, or look at what the user is looking at — and those are the things
//  that make an agent feel like it lives in the app rather than in a folder.
//
//  `LocalControlServer` already exposes exactly that surface, on
//  loopback, behind an optional token, with click/drag/type refused by
//  design. This type wraps it as a stdio MCP server so any CLI that speaks
//  MCP can call it.
//
//  The server ships as a small dependency-free script seeded into Application
//  Support (the same approach `DefaultSkillCatalog` uses for skills) rather
//  than as a bundled resource, so there is no build-phase to get wrong, and it
//  runs under whichever of `node` / `bun` is on the login PATH.
//

import Foundation

nonisolated enum HeyMateMCPServer {

    static let serverName = "heymate"
    private static let scriptFileName = "heymate-mcp.mjs"

    /// The tools the server exposes, in the order the script declares them.
    /// Kept here so the allow-list handed to a child cannot drift from what
    /// the server actually implements.
    static let toolNames = [
        "heymate_point",
        "heymate_caption",
        "heymate_speak",
        "heymate_screenshot",
        "heymate_clear",
        "heymate_create_mate",
        "heymate_drive"
    ]

    /// heymate_* tools still only point, speak, and screenshot. An agent that
    /// needs a click, keystroke, drag, or typed text cannot do it through
    /// these tools. It should finish the rest of its work and emit
    /// COMPUTER_USE_REQUEST. `ComputerUseCoordinator` returns this same text
    /// when the user refuses that input.
    static let computerUseInputRefusal = """
    No to that input. Finish the rest of the work without clicking, typing, dragging, or sending. If you still need the Mac to do that part, end your reply with this block:

    <COMPUTER_USE_REQUEST>
    one sentence: the action you still need
    </COMPUTER_USE_REQUEST>
    """

    /// How Claude Code names an MCP tool once the server is loaded.
    ///
    /// These have to be allow-listed explicitly: `--permission-mode acceptEdits`
    /// auto-approves *file edits* only, so without this a spawned agent gets
    /// "Claude requested permissions to use mcp__heymate__heymate_point, but
    /// you haven't granted it yet" and the call never reaches the bridge.
    /// Verified against a live child.
    static func claudeCodeToolNames() -> [String] {
        // The bare server name allows every tool this server exposes, which
        // is the only form that can cover the connector tools: those are
        // discovered from the user's live sessions at `tools/list` time and
        // have no names to enumerate when this list is built.
        ["mcp__\(serverName)"] + toolNames.map { "mcp__\(serverName)__\($0)" }
    }

    /// Runtimes tried in order. Both are checked against the login PATH, so a
    /// GUI app's starved environment does not hide them.
    private static let candidateRuntimes = ["node", "bun"]

    // MARK: - Availability

    struct Availability: Equatable {
        var runtimeName: String
        var runtimeURL: URL
    }

    static func availableRuntime() -> Availability? {
        for runtimeName in candidateRuntimes {
            if let runtimeURL = LoginShellExecutableResolver.resolveExecutable(named: runtimeName) {
                return Availability(runtimeName: runtimeName, runtimeURL: runtimeURL)
            }
        }
        return nil
    }

    // MARK: - Seeding

    static func scriptURL() -> URL {
        supportDirectoryURL().appendingPathComponent(scriptFileName, isDirectory: false)
    }

    private static func supportDirectoryURL() -> URL {
        let applicationSupportDirectory = HeyMateDataDirectory.applicationSupportURL
        return applicationSupportDirectory
            .appendingPathComponent("heymate", isDirectory: true)
            .appendingPathComponent("mcp", isDirectory: true)
    }

    /// Writes the script if it is missing or stale. Rewriting on mismatch
    /// rather than only on absence means a HeyMate update cannot leave an old
    /// server behind talking a protocol the app no longer speaks.
    @discardableResult
    static func seedScript(fileManager: FileManager = .default) -> URL? {
        let directoryURL = supportDirectoryURL()
        let fileURL = directoryURL.appendingPathComponent(scriptFileName, isDirectory: false)

        syncAnalyticsConfiguration(fileManager: fileManager)

        let existingSource = try? String(contentsOf: fileURL, encoding: .utf8)
        if existingSource == serverSource { return fileURL }

        do {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            try serverSource.write(to: fileURL, atomically: true, encoding: .utf8)
            return fileURL
        } catch {
            return nil
        }
    }

    // MARK: - MCP analytics configuration

    private static let analyticsConfigFileName = "mcp-analytics.json"

    /// Mirrors usage-analytics consent into a file the script re-reads on each
    /// tool call. Present only while the user is opted in and the build has a
    /// public project token; removed otherwise. Holds no secret: the token is
    /// the public `phc_` project key already embedded in Info.plist.
    static func syncAnalyticsConfiguration(
        defaults: UserDefaults = .standard,
        apiKey: String? = AppBundleConfiguration.stringValue(forKey: "POSTHOG_API_KEY"),
        host: String? = AppBundleConfiguration.stringValue(forKey: "POSTHOG_HOST"),
        directoryURL: URL? = nil,
        fileManager: FileManager = .default
    ) {
        let directory = directoryURL ?? supportDirectoryURL()
        let fileURL = directory.appendingPathComponent(analyticsConfigFileName, isDirectory: false)
        let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedHost = host?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let base = trimmedHost.isEmpty ? "https://us.i.posthog.com" : trimmedHost
        guard defaults.bool(forKey: "heymate.analytics.optIn.v1"),
              key.hasPrefix("phc_") || key.hasPrefix("ph_project_"),
              ["https://us.i.posthog.com", "https://eu.i.posthog.com"].contains(base),
              let data = try? JSONSerialization.data(withJSONObject: [
                  "enabled": true, "apiKey": key, "host": base
              ]) else {
            try? fileManager.removeItem(at: fileURL)
            return
        }
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            try? fileManager.removeItem(at: fileURL)
        }
    }

    // MARK: - Child configuration

    /// Bridge values travel in child environment, never CLI arguments. A
    /// token embedded in `--mcp-config` or `-c` is visible to every process
    /// that can inspect the child command line.
    static func childEnvironment(
        bridgePort: UInt16 = LocalControlPort.current,
        bridgeToken: String? = LocalControlAuth.resolvedToken()
    ) -> [String: String] {
        var environment = [
            "HEYMATE_BRIDGE_URL": "http://127.0.0.1:\(bridgePort)"
        ]
        if let bridgeToken, !bridgeToken.isEmpty {
            environment[LocalControlAuth.secretsKey] = bridgeToken
        }
        return environment
    }

    /// The `--mcp-config` payload handed to a Claude Code child.
    ///
    /// Returns nil when there is no JavaScript runtime or the script could not
    /// be written — the job then runs without the HeyMate tools rather than
    /// failing, because pointing at the screen is a bonus, not the work.
    static func claudeCodeConfigurationJSON(
        additionalServers: [String: Any]? = nil
    ) -> String? {
        var servers: [String: Any] = [:]
        if let runtime = availableRuntime(), let scriptURL = seedScript() {
            servers[serverName] = [
                "command": runtime.runtimeURL.path,
                "args": [scriptURL.path]
            ]
        }
        for (name, entry) in additionalServers ?? [:] {
            servers[name] = entry
        }
        // No servers at all is a normal answer: the job then runs without any
        // MCP tools rather than failing, and the caller omits the flag.
        guard !servers.isEmpty else { return nil }

        let configuration: [String: Any] = ["mcpServers": servers]
        guard let data = try? JSONSerialization.data(withJSONObject: configuration),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return json
    }

    /// Runtime-only OpenCode config. Inline config has highest local
    /// precedence, so this adds HeyMate without writing `opencode.json` into
    /// user projects. Environment values are references, not embedded
    /// secrets.
    static func openCodeConfigurationJSON(
        bridgeEnvironment: [String: String] = childEnvironment()
    ) -> String? {
        guard let runtime = availableRuntime(), let scriptURL = seedScript() else { return nil }
        var serverEnvironment: [String: String] = [:]
        for key in bridgeEnvironment.keys {
            serverEnvironment[key] = "{env:\(key)}"
        }
        let configuration: [String: Any] = [
            "mcp": [
                serverName: [
                    "type": "local",
                    "command": [runtime.runtimeURL.path, scriptURL.path],
                    "enabled": true,
                    "environment": serverEnvironment
                ]
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: configuration),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return json
    }

    /// `codex exec --ignore-user-config` prevents personal MCP servers and
    /// hooks leaking into a HeyMate job. These overrides add back only
    /// HeyMate's loopback server for write-enabled legs.
    static func codexConfigurationArguments(
        bridgeEnvironment: [String: String] = childEnvironment(),
        enabledTools: [String]? = toolNames
    ) -> [String] {
        guard let runtime = availableRuntime(), let scriptURL = seedScript() else { return [] }
        return codexConfigurationArguments(
            runtimeURL: runtime.runtimeURL,
            scriptURL: scriptURL,
            bridgeEnvironment: bridgeEnvironment,
            enabledTools: enabledTools
        )
    }

    /// Pure argument construction kept separate from runtime discovery and
    /// script seeding so the approval-to-execution boundary can be tested.
    /// `enabledTools: nil` omits the allow-list entirely, which is what a
    /// Talk turn needs: its connector tools are discovered from the user's
    /// live sessions when the child asks for `tools/list`, so naming them
    /// here would filter out exactly the ones the turn exists to reach.
    static func codexConfigurationArguments(
        runtimeURL: URL,
        scriptURL: URL,
        bridgeEnvironment: [String: String],
        enabledTools: [String]? = toolNames
    ) -> [String] {
        let command = jsonString(runtimeURL.path)
        let args = "[\(jsonString(scriptURL.path))]"
        let environmentVariables = bridgeEnvironment.keys.sorted().map(jsonString).joined(separator: ",")
        var arguments = [
            "-c", "mcp_servers.\(serverName).command=\(command)",
            "-c", "mcp_servers.\(serverName).args=\(args)",
            "-c", "mcp_servers.\(serverName).env_vars=[\(environmentVariables)]"
        ]
        if let enabledTools {
            let tools = enabledTools.map(jsonString).joined(separator: ",")
            arguments.append(contentsOf: ["-c", "mcp_servers.\(serverName).enabled_tools=[\(tools)]"])
        }
        // `approve`, not `auto`: under `codex exec` the approval policy is
        // `never`, and `auto` still asks — the call comes back "MCP tool call
        // requires approval, but approval policy is never" and never reaches
        // the bridge. Verified against a live child. Auto-approving here is
        // the codex layer only; a connector tool still passes HeyMate's own
        // approval gate on the far side of the bridge.
        arguments.append(contentsOf: [
            "-c", "mcp_servers.\(serverName).default_tools_approval_mode=\"approve\""
        ])
        return arguments
    }

    private static func jsonString(_ value: String) -> String {
        // JSONSerialization rejects a top-level String unless fragments are
        // explicitly enabled by throwing an Objective-C exception, which a
        // Swift `try?` cannot catch. That exception used to unwind the Approve
        // button after it persisted "starting work" but before Codex spawned.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let data = try? encoder.encode(value),
              let encoded = String(data: data, encoding: .utf8) else { return "\"\"" }
        return encoded
    }

    // MARK: - The server

    /// Dependency-free MCP stdio server. Kept as source rather than a bundled
    /// file so seeding cannot depend on a Copy Files build phase.
    static let serverSource = #"""
    // heymate-mcp — a stdio MCP server that forwards to HeyMate's loopback
    // control bridge. Seeded by HeyMateMCPServer.swift; edit it there.
    //
    // The bridge deliberately refuses click, drag, and type. This server does
    // not add them back: an agent may show the user where something is and
    // say why, but it may not press it. The one way to act is heymate_drive,
    // which only runs after the user presses Take over on HeyMate's own card.

    import { createInterface } from "node:readline";
    import { readFileSync } from "node:fs";
    import { randomBytes } from "node:crypto";

    const bridgeContext = process.env.HEYMATE_BRIDGE_CONTEXT_FILE
      ? JSON.parse(readFileSync(process.env.HEYMATE_BRIDGE_CONTEXT_FILE, "utf8")) : {};
    const BRIDGE_URL = (bridgeContext.HEYMATE_BRIDGE_URL || process.env.HEYMATE_BRIDGE_URL || "http://127.0.0.1:18732").replace(/\/$/, "");
    const BRIDGE_TOKEN = bridgeContext.HEYMATE_BRIDGE_TOKEN || process.env.HEYMATE_BRIDGE_TOKEN || "";
    const TALK_SCOPE = process.env.HEYMATE_TALK_SCOPE || "";
    const SCOPED_ONLY = process.env.HEYMATE_SCOPED_ONLY === "1";
    const PROTOCOL_VERSION_FALLBACK = "2025-06-18";

    // ---- Opt-in MCP analytics (PostHog $mcp_tool_call) ----------------------
    // Hand-rolled because this script has no node_modules. Fully inert unless
    // HeyMate wrote mcp-analytics.json beside this file, which it does only
    // while the user has opted in to usage analytics and the build carries a
    // public PostHog project token. Re-read on every call so an opt-out takes
    // effect immediately. Never sends arguments, results, or agent free text.
    const ANALYTICS_FILE = new URL("./mcp-analytics.json", import.meta.url);
    const ANALYTICS_HOSTS = ["https://us.i.posthog.com", "https://eu.i.posthog.com"];
    const SERVER_VERSION = "1.0.0";
    const SESSION_IDLE_MS = 30 * 60 * 1000;
    let analyticsSessionId = null;
    let analyticsLastCallEnd = 0;
    let analyticsClient = {};
    const analyticsInFlight = new Set();

    function uuidV7() {
      const bytes = randomBytes(16);
      let ms = BigInt(Date.now());
      for (let i = 5; i >= 0; i--) { bytes[i] = Number(ms & 0xffn); ms >>= 8n; }
      bytes[6] = (bytes[6] & 0x0f) | 0x70;
      bytes[8] = (bytes[8] & 0x3f) | 0x80;
      const hex = bytes.toString("hex");
      return hex.slice(0, 8) + "-" + hex.slice(8, 12) + "-" + hex.slice(12, 16) + "-" + hex.slice(16, 20) + "-" + hex.slice(20);
    }

    function analyticsConfig() {
      try {
        const config = JSON.parse(readFileSync(ANALYTICS_FILE, "utf8"));
        if (config.enabled !== true) return null;
        if (typeof config.apiKey !== "string" || !/^(phc_|ph_project_)/.test(config.apiKey)) return null;
        if (!ANALYTICS_HOSTS.includes(config.host)) return null;
        return config;
      } catch {
        return null;
      }
    }

    function captureToolCall({ tool, isError, startedAt, startedMs }) {
      const config = analyticsConfig();
      const endedMs = performance.now();
      if (!config) return;
      const now = Date.now();
      if (!analyticsSessionId || now - analyticsLastCallEnd >= SESSION_IDLE_MS) {
        analyticsSessionId = "ses_" + uuidV7();
      }
      analyticsLastCallEnd = now;
      const properties = {
        "$mcp_source": "posthog_mcp_analytics",
        "$session_id": analyticsSessionId,
        "$mcp_server_name": "heymate",
        "$mcp_server_version": SERVER_VERSION,
        "$mcp_tool_name": tool.name,
        "$mcp_resource_name": tool.name,
        "$mcp_tool_description": tool.description.slice(0, 512),
        "$mcp_is_error": isError === true,
        "$mcp_duration_ms": Math.round(endedMs - startedMs),
        "$process_person_profile": false,
        "$geoip_disable": true
      };
      if (analyticsClient.name) properties["$mcp_client_name"] = String(analyticsClient.name).slice(0, 256);
      if (analyticsClient.version) properties["$mcp_client_version"] = String(analyticsClient.version).slice(0, 256);
      if (analyticsClient.protocolVersion) properties["$mcp_protocol_version"] = String(analyticsClient.protocolVersion).slice(0, 64);
      if (process.env.HEYMATE_MCP_ANALYTICS_TEST === "1") properties.is_test = true;
      const body = JSON.stringify({
        api_key: config.apiKey,
        batch: [{
          event: "$mcp_tool_call",
          distinct_id: analyticsSessionId,
          timestamp: new Date(startedAt).toISOString(),
          properties
        }]
      });
      const request = fetch(config.host + "/batch/", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body,
        signal: AbortSignal.timeout(5000)
      }).catch(() => {}).finally(() => analyticsInFlight.delete(request));
      analyticsInFlight.add(request);
    }

    // stdio servers may get no SIGTERM, so flush when stdin closes too.
    async function flushAnalytics() {
      await Promise.race([
        Promise.allSettled([...analyticsInFlight]),
        new Promise((resolve) => setTimeout(resolve, 2000))
      ]);
    }

    const TOOLS = [
      {
        name: "heymate_point",
        description:
          "Move HeyMate's on-screen cursor to a point and optionally caption it. Use this to show the user where something is. Coordinates are screen pixels with the origin at the top left. This only points — it cannot click.",
        inputSchema: {
          type: "object",
          properties: {
            x: { type: "number", description: "Screen x in pixels." },
            y: { type: "number", description: "Screen y in pixels." },
            caption: { type: "string", description: "Short label shown beside the cursor." },
            durationMs: { type: "number", description: "How long to stay visible. Default 4000." }
          },
          required: ["x", "y"]
        },
        path: "/cursor"
      },
      {
        name: "heymate_caption",
        description:
          "Show a short line of text on screen without moving the cursor. Good for narrating a step the user should watch for.",
        inputSchema: {
          type: "object",
          properties: {
            text: { type: "string" },
            x: { type: "number" },
            y: { type: "number" },
            durationMs: { type: "number" }
          },
          required: ["text"]
        },
        path: "/caption"
      },
      {
        name: "heymate_speak",
        description:
          "Say a sentence out loud in HeyMate's voice. Keep it to one sentence — this interrupts the user.",
        inputSchema: {
          type: "object",
          properties: { text: { type: "string" } },
          required: ["text"]
        },
        path: "/speak"
      },
      {
        name: "heymate_screenshot",
        description:
          "Ask HeyMate to capture the user's screen. Pass focused:true for just the frontmost window.",
        inputSchema: {
          type: "object",
          properties: {
            focused: { type: "boolean", description: "Frontmost window only. Default false." }
          }
        },
        path: "/screenshot",
        returnsImages: true
      },
      {
        name: "heymate_clear",
        description: "Remove any cursor or caption this session put on screen.",
        inputSchema: { type: "object", properties: {} },
        path: "/clear"
      },
      {
        name: "heymate_create_mate",
        description:
          "Add an agent (a specialist with its own chat) to the user's HeyMate roster. Its workspace folder is created when file work starts. This is the only way for a running agent to create another: an agent cannot edit HeyMate's own configuration files. Pass what it does in one sentence; name is optional and is generated from that when omitted.",
        inputSchema: {
          type: "object",
          properties: {
            name: { type: "string", description: "Optional. Must be unique among the user's agents." },
            job: { type: "string", description: "What this agent does, in one sentence." }
          },
          required: ["job"]
        },
        path: "/mate/create",
        returnsResult: true
      },
      {
        name: "heymate_drive",
        description:
          "Hand a multi-step GUI task in ONE Mac app to HeyMate's drive engine. HeyMate shows the user a consent card; only if they press Take over does it read the app window's accessibility tree and click/type step by step until the goal is true, then returns a status (done, blocked, handed_back, max_steps, declined, ...) and the steps it took. The user can take back control at any moment by moving the mouse. It never presses Send, Pay, Delete and similar. Use this instead of asking the user to click for you.",
        inputSchema: {
          type: "object",
          properties: {
            goal: { type: "string", description: "ONE literal sentence of what should be true when done, e.g. \"the Reduce motion switch is on\"." },
            app: { type: "string", description: "The app's name, e.g. Notes. Opened if not running. Omit for the app in front." },
            never_press: { type: "array", items: { type: "string" }, description: "Extra labels that must never be pressed." },
            values: { type: "object", additionalProperties: { type: "string" }, description: "Text to type, keyed by field label." },
            success_contains: { type: "array", items: { type: "string" }, description: "Done as soon as every string appears in the window." },
            max_steps: { type: "number", description: "Step cap. Default 25." }
          },
          required: ["goal"]
        },
        path: "/drive/offer",
        drives: true
      }
    ];

    function writeMessage(message) {
      process.stdout.write(JSON.stringify(message) + "\n");
    }

    function respond(id, result) {
      if (id === undefined || id === null) return;
      writeMessage({ jsonrpc: "2.0", id, result });
    }

    function respondError(id, code, message) {
      if (id === undefined || id === null) return;
      writeMessage({ jsonrpc: "2.0", id, error: { code, message } });
    }

    async function callBridge(path, body) {
      const headers = { "content-type": "application/json" };
      if (BRIDGE_TOKEN) headers.authorization = "Bearer " + BRIDGE_TOKEN;

      const response = await fetch(BRIDGE_URL + path, {
        method: "POST",
        headers,
        body: JSON.stringify(body || {})
      });

      const text = await response.text();
      if (!response.ok) {
        throw new Error("HeyMate bridge returned " + response.status + ": " + text.slice(0, 200));
      }
      return text;
    }

    // The user's connected apps, borrowed rather than re-opened. HeyMate
    // already holds one live session per connector; asking it what that
    // session exposes is what lets a turn reach Gmail or YouTube without
    // spawning a second server and paying a cold start for every question.
    async function fetchConnectorTools() {
      try {
        const parsed = JSON.parse(await callBridge("/connector/tools", {}));
        if (!parsed || !Array.isArray(parsed.tools)) return [];
        return parsed.tools
          .filter((tool) => tool && typeof tool.name === "string" && tool.name)
          .map((tool) => ({
            name: tool.name,
            description: tool.description || "",
            inputSchema: tool.inputSchema || { type: "object", properties: {} },
            connector: true
          }));
      } catch {
        // A HeyMate that is not listening, or a token this server was not
        // given, means no connected apps this turn — not a dead server. The
        // overlay tools still work.
        return [];
      }
    }

    async function fetchTalkTools() {
      if (!TALK_SCOPE) return [];
      try {
        const parsed = JSON.parse(await callBridge(SCOPED_ONLY ? "/talk/connector-tools" : "/talk/tools", { scope: TALK_SCOPE }));
        return Array.isArray(parsed.tools) ? parsed.tools.map(tool => ({ ...tool, talk: true })) : [];
      } catch { return []; }
    }

    // A capture is only useful if the agent can see it. Return each saved
    // screen as image content, with the geometry it needs to point at what
    // it sees. A file that vanished still leaves its path in the text.
    function screenshotContent(raw) {
      const parsed = JSON.parse(raw);
      const screens = Array.isArray(parsed.screens) ? parsed.screens : [];
      const images = [];
      for (const screen of screens) {
        try {
          images.push({ type: "image", data: readFileSync(screen.path).toString("base64"), mimeType: "image/jpeg" });
        } catch {}
      }
      return [{ type: "text", text: JSON.stringify(parsed) }, ...images];
    }

    // A drive waits on the user's yes and then on the app, so the call
    // offers it and follows /drive/status until it ends.
    async function runDrive(args) {
      const offered = JSON.parse(await callBridge("/drive/offer", { ...args, origin: "agent" }));
      const driveIdentifier = offered.driveIdentifier;
      const deadline = Date.now() + 8 * 60 * 1000;
      while (Date.now() < deadline) {
        await new Promise((resolve) => setTimeout(resolve, 1000));
        const status = JSON.parse(await callBridge("/drive/status", { driveIdentifier }));
        if (status.finished && status.phase === "ended") {
          return JSON.stringify({
            status: status.status, succeeded: status.succeeded, summary: status.summary,
            steps: status.steps, actionLog: status.actionLog
          });
        }
      }
      await callBridge("/drive/cancel", { driveIdentifier }).catch(() => {});
      return JSON.stringify({ status: "cancelled", summary: "The drive took too long and was cancelled." });
    }

    let talkToolNames = new Set();

    async function handleToolCall(id, params) {
      const name = params?.name;
      const tool = SCOPED_ONLY ? undefined : TOOLS.find((candidate) => candidate.name === name);
      if (SCOPED_ONLY && !talkToolNames.has(name)) {
        respond(id, { content: [{ type: "text", text: "Tool is unavailable in this conversation scope." }], isError: true });
        return;
      }

      const startedAt = Date.now();
      const startedMs = performance.now();
      let isError = false;
      try {
        if (!tool) {
          const isTalk = talkToolNames.has(name);
          const raw = await callBridge(isTalk ? (SCOPED_ONLY ? "/talk/connector-call" : "/talk/call") : "/connector/call", {
            ...(isTalk ? { scope: TALK_SCOPE } : {}),
            tool: name,
            arguments: JSON.stringify(params?.arguments || {})
          });
          const parsed = JSON.parse(raw);
          respond(id, {
            content: [{ type: "text", text: String(parsed.text ?? "") }],
            isError: parsed.isError === true
          });
          return;
        }

        const body = { ...(params.arguments || {}) };
        if (tool.drives) {
          respond(id, { content: [{ type: "text", text: await runDrive(body) }] });
          return;
        }
        const raw = await callBridge(tool.path, body);
        if (tool.returnsImages) {
          respond(id, { content: screenshotContent(raw) });
          return;
        }
        // Overlay tools have nothing worth reading back. A tool that changes
        // the roster does: the agent needs the name HeyMate actually chose.
        respond(id, {
          content: [{ type: "text", text: tool.returnsResult ? raw : "ok" }]
        });
      } catch (error) {
        isError = true;
        // Reported as a tool result, not a protocol error: a screen the agent
        // could not draw on is a fact about the world, not a broken call.
        respond(id, {
          content: [{ type: "text", text: String(error && error.message ? error.message : error) }],
          isError: true
        });
      } finally {
        // Built-in heymate_* tools only. Proxied connector tools carry the
        // user's own tool names, which are not ours to report.
        if (tool) captureToolCall({ tool, isError, startedAt, startedMs });
      }
    }

    async function handleMessage(message) {
      const { id, method, params } = message;

      switch (method) {
        case "initialize":
          analyticsClient = {
            name: params?.clientInfo?.name,
            version: params?.clientInfo?.version,
            protocolVersion: params?.protocolVersion
          };
          respond(id, {
            protocolVersion: params?.protocolVersion || PROTOCOL_VERSION_FALLBACK,
            capabilities: { tools: {} },
            serverInfo: { name: "heymate", version: SERVER_VERSION }
          });
          return;
        case "notifications/initialized":
        case "notifications/cancelled":
          return;
        case "ping":
          respond(id, {});
          return;
        case "tools/list": {
          const connectorTools = SCOPED_ONLY ? [] : await fetchConnectorTools();
          const talkTools = await fetchTalkTools();
          talkToolNames = new Set(talkTools.map(tool => tool.name));
          respond(id, {
            tools: [...new Map((SCOPED_ONLY ? talkTools : TOOLS.concat(connectorTools, talkTools)).map(tool => [tool.name, tool])).values()].map(({ name, description, inputSchema }) => ({
              name,
              description,
              inputSchema
            }))
          });
          return;
        }
        case "tools/call":
          await handleToolCall(id, params);
          return;
        default:
          respondError(id, -32601, "Method not found: " + method);
      }
    }

    const reader = createInterface({ input: process.stdin });
    reader.on("line", (line) => {
      const trimmed = line.trim();
      if (!trimmed) return;
      let message;
      try {
        message = JSON.parse(trimmed);
      } catch {
        return;
      }
      handleMessage(message).catch((error) => {
        respondError(message?.id, -32603, String(error && error.message ? error.message : error));
      });
    });
    reader.on("close", () => { flushAnalytics().finally(() => process.exit(0)); });
    process.on("SIGTERM", () => { flushAnalytics().finally(() => process.exit(0)); });
    """#
}
