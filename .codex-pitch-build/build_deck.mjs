import fs from "node:fs/promises";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { Presentation, PresentationFile } from "@oai/artifact-tool";

const { SKILL_DIR, TMP_DIR, WORKSPACE_DIR, FINAL_PPTX } = process.env;
if (![SKILL_DIR, TMP_DIR, WORKSPACE_DIR, FINAL_PPTX].every(value => path.isAbsolute(value ?? ""))) {
  throw new Error("Missing absolute presentation paths");
}

const { resolvePresentationFont, finalizePresentation } = await import(
  pathToFileURL(path.join(SKILL_DIR, "container_tools/artifact_tool_utils.mjs")).href,
);

await fs.mkdir(TMP_DIR, { recursive: true });
await fs.mkdir(path.dirname(FINAL_PPTX), { recursive: true });

const W = 1280;
const H = 720;
const FONT = "Inter";
const C = {
  forest: "#24372B",
  ink: "#17221D",
  green: "#84C99D",
  mint: "#DDEFE0",
  paper: "#F4F6F1",
  white: "#FFFFFF",
  muted: "#6F7D74",
  line: "#D6E0D6",
  coral: "#D67A6F",
  coralLight: "#F5E5E2",
  gold: "#D8B86A",
  goldLight: "#F3ECD7",
};

const presentation = Presentation.create({ slideSize: { width: W, height: H } });

function box(slide, x, y, w, h, fill = "none", lineFill = "none", radius = 0) {
  return slide.shapes.add({
    geometry: radius ? "roundRect" : "rect",
    position: { left: x, top: y, width: w, height: h },
    fill,
    line: { style: "solid", fill: lineFill, width: lineFill === "none" ? 0 : 1 },
    ...(radius ? { borderRadius: radius } : {}),
  });
}

function text(slide, value, x, y, w, h, size, color = C.ink, opts = {}) {
  const shape = slide.shapes.add({
    geometry: "textbox",
    position: { left: x, top: y, width: w, height: h },
    fill: "none",
    line: { style: "solid", fill: "none", width: 0 },
  });
  shape.text = value;
  shape.text.style = {
    typeface: FONT,
    fontSize: size,
    color,
    bold: Boolean(opts.bold),
    italic: Boolean(opts.italic),
    alignment: opts.align ?? "left",
    verticalAlignment: opts.valign ?? "top",
    autoFit: opts.autoFit ?? "shrinkText",
    lineSpacing: opts.lineSpacing ?? 1.05,
    insets: opts.insets ?? { top: 0, right: 0, bottom: 0, left: 0 },
  };
  return shape;
}

function rule(slide, x, y, w, color = C.line, width = 1) {
  return slide.shapes.add({
    geometry: "line",
    position: { left: x, top: y, width: w, height: 0 },
    fill: "none",
    line: { style: "solid", fill: color, width },
  });
}

function pill(slide, label, x, y, w, fill = C.mint, color = C.forest) {
  const p = box(slide, x, y, w, 30, fill, "none", 15);
  p.text = label;
  p.text.style = { typeface: FONT, fontSize: 12, bold: true, color, alignment: "center", verticalAlignment: "middle", autoFit: "shrinkText" };
  return p;
}

function footer(slide, page, label = "HARVESTGUARD") {
  text(slide, label, 64, 682, 420, 18, 11, C.muted, { bold: true });
  text(slide, String(page).padStart(2, "0"), 1190, 682, 26, 18, 11, C.muted, { bold: true, align: "right" });
}

function sectionTitle(slide, kicker, titleValue, page, note = "") {
  slide.background.fill = C.paper;
  text(slide, kicker.toUpperCase(), 64, 42, 560, 18, 11, C.muted, { bold: true });
  text(slide, titleValue, 64, 72, 1050, 64, 34, C.forest, { bold: true, lineSpacing: 0.95 });
  rule(slide, 64, 150, 1152, C.line, 1);
  if (note) text(slide, note, 64, 162, 1120, 28, 14, C.muted);
  footer(slide, page);
}

function note(slide, value) {
  slide.speakerNotes.textFrame.setText(value);
}

// 1. Cover
{
  const s = presentation.slides.add();
  s.background.fill = C.forest;
  text(s, "HARVESTGUARD · PROJECT PITCH", 72, 64, 620, 24, 12, C.green, { bold: true });
  text(s, "Compliance-aware\nliquidity for\ntokenized assets", 72, 136, 720, 246, 52, C.white, { bold: true, lineSpacing: 0.9 });
  text(s, "A Uniswap v4 hook that keeps RWA markets\nclose to verified value while enforcing eligibility at execution.", 76, 424, 610, 66, 20, "#D7E6D9", { lineSpacing: 1.1 });
  rule(s, 76, 544, 150, C.green, 3);
  text(s, "Sepolia testnet integration live", 76, 568, 360, 24, 14, C.green, { bold: true });
  text(s, "HarvestGuard", 890, 584, 300, 28, 18, C.white, { bold: true, align: "right" });
  text(s, "RWA market integrity layer", 890, 612, 300, 22, 12, "#B9CCBC", { align: "right" });
  note(s, "Project sources: README.md; src/HarvestGuardHook.sol; src/ComplianceRegistry.sol; src/IssuerLiquidityVault.sol; deployments/11155111.json. Deck date: 10 Dec 2026.");
}

// 2. Problem
{
  const s = presentation.slides.add();
  sectionTitle(s, "The opportunity", "RWA markets need a control layer", 2, "Tokenized assets bring regulated value on-chain. The pool still needs a way to express that value in every trade.");
  text(s, "On-chain settlement is fast.\nTrust is slower.", 64, 236, 400, 132, 34, C.forest, { bold: true, lineSpacing: 0.95 });
  const items = [
    ["PRICE INTEGRITY", "A pool price can drift away from the latest verified NAV.", C.mint, C.forest],
    ["ACCESS CONTROL", "Eligibility rules must hold at the moment a swap or LP action executes.", C.goldLight, C.forest],
    ["LIQUIDITY BEHAVIOR", "Liquidity should reinforce fair value and support orderly redemption.", C.coralLight, C.forest],
  ];
  items.forEach(([head, body, fill, color], i) => {
    const x = 520 + i * 234;
    box(s, x, 232, 204, 216, fill, "none", 18);
    text(s, head, x + 20, 258, 164, 26, 12, color, { bold: true });
    text(s, body, x + 20, 302, 164, 110, 19, C.ink, { bold: true, lineSpacing: 1.05 });
  });
  box(s, 64, 520, 1088, 72, C.forest, "none", 16);
  text(s, "HarvestGuard combines the three controls at the pool boundary.", 92, 542, 920, 28, 22, C.white, { bold: true, valign: "middle" });
  note(s, "Source: README.md describes the product as tying a pool to an attested reference price, enforcing an allowlist, charging direction-aware fees, and funding actively managed liquidity. This slide is a product framing, not a market-size claim.");
}

// 3. Product
{
  const s = presentation.slides.add();
  sectionTitle(s, "The product", "One hook, three protections", 3, "HarvestGuard turns policy into pool behavior through Uniswap v4 hook callbacks.");
  const hook = box(s, 522, 258, 238, 160, C.forest, "none", 22);
  text(s, "HarvestGuard\nHook", 550, 292, 182, 72, 30, C.white, { bold: true, align: "center", valign: "middle", lineSpacing: 0.95 });
  const rows = [
    { y: 204, title: "NAV anchor", body: "ReferenceOracle supplies the attested price used by the pool.", tag: "beforeSwap", fill: C.mint },
    { y: 352, title: "Compliance gate", body: "ComplianceRegistry checks wallet eligibility for swaps and LP actions.", tag: "beforeSwap + beforeAddLiquidity", fill: C.goldLight },
    { y: 500, title: "Issuer liquidity vault", body: "Concentrated liquidity re-centers around NAV or the redemption price.", tag: "rebalance", fill: C.coralLight },
  ];
  rows.forEach((r, i) => {
    const left = box(s, 72, r.y, 366, 100, r.fill, "none", 16);
    text(s, r.title, 96, r.y + 18, 210, 28, 21, C.forest, { bold: true });
    text(s, r.body, 96, r.y + 51, 302, 36, 13, C.ink);
    const tag = pill(s, r.tag, 800, r.y + 34, i === 1 ? 230 : 130, C.white, C.forest);
    s.shapes.connect(left, hook, { kind: "straight", fromSide: "right", toSide: "left", line: { style: "solid", fill: C.green, width: 2 }, head: { type: "triangle", width: "sm", length: "sm" } });
    s.shapes.connect(hook, tag, { kind: "straight", fromSide: "right", toSide: "left", line: { style: "solid", fill: C.green, width: 2 }, head: { type: "triangle", width: "sm", length: "sm" } });
  });
  note(s, "Sources: src/HarvestGuardHook.sol (getHookPermissions, beforeSwap, beforeAddLiquidity, setTrustedRouter); src/ReferenceOracle.sol; src/ComplianceRegistry.sol; src/IssuerLiquidityVault.sol.");
}

// 4. System flow
{
  const s = presentation.slides.add();
  sectionTitle(s, "The execution path", "A compliant swap moves through the stack", 4, "The user keeps the wallet. The hook keeps the rules close to settlement.");
  const user = box(s, 76, 270, 168, 92, C.white, C.line, 18);
  text(s, "MetaMask\ntrader", 96, 292, 128, 48, 22, C.forest, { bold: true, align: "center", valign: "middle" });
  const router = box(s, 302, 270, 176, 92, C.mint, "none", 18);
  text(s, "Trusted\nrouter", 322, 292, 136, 48, 22, C.forest, { bold: true, align: "center", valign: "middle" });
  const manager = box(s, 536, 252, 224, 128, C.forest, "none", 20);
  text(s, "PoolManager\n+ RWA pool", 564, 285, 168, 62, 24, C.white, { bold: true, align: "center", valign: "middle", lineSpacing: 0.95 });
  const oracle = box(s, 840, 182, 300, 82, C.goldLight, "none", 16);
  text(s, "ReferenceOracle\nattested NAV", 866, 202, 248, 42, 19, C.forest, { bold: true, align: "center", valign: "middle" });
  const compliance = box(s, 840, 294, 300, 82, C.coralLight, "none", 16);
  text(s, "ComplianceRegistry\nwallet eligibility", 866, 314, 248, 42, 19, C.forest, { bold: true, align: "center", valign: "middle" });
  const vault = box(s, 840, 406, 300, 82, C.mint, "none", 16);
  text(s, "IssuerLiquidityVault\nactive liquidity", 866, 426, 248, 42, 19, C.forest, { bold: true, align: "center", valign: "middle" });
  s.shapes.connect(user, router, { kind: "straight", fromSide: "right", toSide: "left", line: { style: "solid", fill: C.forest, width: 2 }, head: { type: "triangle", width: "sm", length: "sm" } });
  s.shapes.connect(router, manager, { kind: "straight", fromSide: "right", toSide: "left", line: { style: "solid", fill: C.forest, width: 2 }, head: { type: "triangle", width: "sm", length: "sm" } });
  [oracle, compliance, vault].forEach(source => s.shapes.connect(source, manager, { kind: "elbow", fromSide: "left", toSide: "right", line: { style: "solid", fill: C.green, width: 2 }, head: { type: "triangle", width: "sm", length: "sm" } }));
  pill(s, "beforeSwap", 566, 412, 164, C.coralLight, C.forest);
  text(s, "Rules execute before balances move.", 76, 512, 570, 36, 24, C.forest, { bold: true });
  text(s, "The trusted router is allowlisted by the hook, while the user remains compliance-approved through tx.origin.", 76, 552, 650, 44, 16, C.muted);
  note(s, "Sources: src/HarvestGuardHook.sol (_checkCompliance, trustedRouter); src/ComplianceRegistry.sol; src/IssuerLiquidityVault.sol; lib/v4-periphery/lib/v4-core/src/test/PoolSwapTest.sol.");
}

// 5. Economics
{
  const s = presentation.slides.add();
  sectionTitle(s, "The mechanism", "Directional fees and circuit breakers", 5, "The hook makes the fee depend on where the trade moves the pool relative to its anchor.");
  text(s, "Trade direction matters", 64, 222, 360, 34, 24, C.forest, { bold: true });
  text(s, "Trades that restore the anchor receive the lowest fee. Trades that deepen deviation pay more, up to the configured cap.", 64, 270, 350, 104, 18, C.muted, { lineSpacing: 1.08 });
  const steps = [
    { x: 486, w: 204, fill: C.mint, title: "0.01%", sub: "min fee", body: "Restores anchor" },
    { x: 712, w: 204, fill: C.goldLight, title: "0.05%", sub: "base fee", body: "Inside tolerance band" },
    { x: 938, w: 204, fill: C.coralLight, title: "1.00%", sub: "max fee", body: "Outside band or stale NAV" },
  ];
  steps.forEach((st, i) => {
    box(s, st.x, 218, st.w, 182, st.fill, "none", 18);
    text(s, st.title, st.x + 22, 250, st.w - 44, 42, 34, C.forest, { bold: true });
    text(s, st.sub, st.x + 22, 298, st.w - 44, 24, 12, C.muted, { bold: true });
    text(s, st.body, st.x + 22, 342, st.w - 44, 34, 16, C.ink, { bold: true });
    if (i < steps.length - 1) rule(s, st.x + st.w, 308, 22, C.forest, 2);
  });
  const lower = [
    ["Stale NAV", "Circuit breaker prevents normal trading when the reference is too old."],
    ["Redemption window", "The issuer's committed redemption price becomes the active anchor."],
    ["Dynamic fee pool", "The pool is created with Uniswap v4's dynamic fee flag."],
  ];
  lower.forEach(([head, body], i) => {
    const x = 64 + i * 380;
    rule(s, x, 466, 310, i === 0 ? C.coral : i === 1 ? C.gold : C.green, 3);
    text(s, head, x, 486, 310, 26, 18, C.forest, { bold: true });
    text(s, body, x, 522, 310, 62, 15, C.muted, { lineSpacing: 1.08 });
  });
  note(s, "Sources: src/HarvestGuardHook.sol (_computeFee, _anchor, stale and redemption logic); script/DeployHarvestGuard.s.sol (minFee 100, baseFee 500, maxFee 10_000, dynamic fee flag). Percentages are token-pool fee units rendered as percentages.");
}

// 6. Deployment proof
{
  const s = presentation.slides.add();
  sectionTitle(s, "Current proof", "The stack is deployed on Sepolia", 6, "The frontend now resolves the live chain manifest and the deployed hook trusts an existing Sepolia test router.");
  pill(s, "CHAIN 11155111 · SEPOLIA", 64, 214, 210, C.forest, C.white);
  text(s, "Deployment manifest", 64, 272, 360, 28, 22, C.forest, { bold: true });
  text(s, "deployments/11155111.json", 64, 308, 360, 24, 14, C.muted, { italic: true });
  const values = [
    ["PoolManager", "0xE03A1074c86CFeDd5C142C4F04F1a1536e203543"],
    ["HarvestGuard hook", "0x0a24Cb34d221E6671905D8a251c536BD40c16880"],
    ["RWA token", "0x1bF10964aC0dA732ea12ec79250d6BC35F75E4e2"],
    ["Quote token", "0x1c7D4B196Cb0C7B01d743Fbc6116a902379C7238"],
    ["Issuer vault", "0x6Bba25f19Cf36391caE98aF9751c51193561701A"],
    ["Trusted router", "0x9B6b46e2c869aa39918Db7f52f5557FE577B6eEe"],
  ];
  const table = s.tables.add({ rows: values.length, columns: 2, left: 464, top: 206, width: 688, height: 364, columnWidths: [190, 498], values });
  values.forEach((_, r) => {
    const cellA = table.getCell(r, 0);
    const cellB = table.getCell(r, 1);
    cellA.fill = r % 2 ? C.white : "#EDF4ED";
    cellB.fill = r % 2 ? C.white : "#EDF4ED";
    cellA.text.style = { typeface: FONT, fontSize: 14, bold: true, color: C.forest, verticalAlignment: "middle" };
    cellB.text.style = { typeface: FONT, fontSize: 13, color: C.ink, verticalAlignment: "middle" };
  });
  box(s, 64, 410, 334, 150, C.white, C.line, 16);
  text(s, "Router trust verified", 88, 436, 286, 28, 20, C.forest, { bold: true });
  text(s, "The hook's trustedRouter flag returns true for the configured Sepolia router.", 88, 480, 278, 52, 16, C.muted);
  note(s, "Sources: deployments/11155111.json; on-chain readback completed 10 Dec 2026; configuration transaction 0xf4e0daf3dcbf574d160985a4f4f4c073e7986f90d2c6214a1ed3c60984c091d5. Official Uniswap deployments reference: https://developers.uniswap.org/deployments.");
}

// 7. Frontend
{
  const s = presentation.slides.add();
  sectionTitle(s, "The experience", "The frontend is shaped around the operator workflow", 7, "MetaMask remains the signing surface. HarvestGuard exposes the state that matters before a trade.");
  const flow = [
    ["01", "Connect wallet", "Read chain manifest and live pool state"],
    ["02", "Check eligibility", "Compliance status is visible before a swap"],
    ["03", "Approve token", "The wallet grants the router input-token allowance"],
    ["04", "Execute swap", "Exact-input trade enters the v4 pool"],
  ];
  flow.forEach(([n, head, body], i) => {
    const x = 64 + i * 286;
    text(s, n, x, 234, 40, 28, 16, C.green, { bold: true });
    rule(s, x, 278, 210, C.green, 3);
    text(s, head, x, 300, 220, 30, 21, C.forest, { bold: true });
    text(s, body, x, 348, 226, 78, 15, C.muted, { lineSpacing: 1.08 });
    if (i < 3) rule(s, x + 222, 320, 34, C.line, 2);
  });
  box(s, 64, 486, 1088, 92, C.forest, "none", 18);
  text(s, "Current readiness", 92, 508, 190, 22, 13, C.green, { bold: true });
  text(s, "Contracts, router trust, and swap UI are live.\nThe Sepolia vault still needs token funding and liquidity before a trade can settle.", 300, 502, 790, 48, 19, C.white, { bold: true, lineSpacing: 1.02 });
  note(s, "Sources: frontend/index.html; frontend/app.js; frontend/serve.py; deployments/11155111.json. The readiness statement reflects the on-chain readback that vault liquidity and both deployer token balances are currently zero.");
}

// 8. Moat
{
  const s = presentation.slides.add();
  sectionTitle(s, "The advantage", "Policy lives where settlement happens", 8, "The architecture is composable for wallets and routers, while the market rules remain attached to the pool.");
  const left = box(s, 64, 220, 470, 300, C.white, C.line, 20);
  text(s, "A programmable policy layer", 94, 252, 400, 32, 25, C.forest, { bold: true });
  const bullets = [
    "NAV-aware fee behavior is enforced by the hook.",
    "Allowlist checks cover swaps and liquidity actions.",
    "The issuer vault can re-center liquidity around the active anchor.",
  ];
  bullets.forEach((b, i) => {
    const y = 330 + i * 54;
    box(s, 96, y + 4, 12, 12, C.green, "none", 6);
    text(s, b, 128, y, 354, 40, 16, C.ink, { bold: true });
  });
  const right = box(s, 670, 220, 482, 300, C.forest, "none", 20);
  text(s, "Composable by design", 702, 252, 410, 32, 25, C.white, { bold: true });
  text(s, "Wallet", 710, 334, 110, 24, 17, C.green, { bold: true });
  text(s, "Router", 870, 334, 110, 24, 17, C.green, { bold: true });
  text(s, "Pool", 1032, 334, 80, 24, 17, C.green, { bold: true });
  rule(s, 790, 346, 62, C.green, 2);
  rule(s, 950, 346, 62, C.green, 2);
  text(s, "The integration surface can change without moving compliance and price controls out of the hook.", 710, 404, 390, 62, 18, C.white, { bold: true, lineSpacing: 1.05 });
  note(s, "Sources: README.md; src/HarvestGuardHook.sol; src/IssuerLiquidityVault.sol; script/ConfigureSepoliaRouter.s.sol. The slide frames architecture characteristics, not a claim of completed production audit or market adoption.");
}

// 9. Roadmap
{
  const s = presentation.slides.add();
  sectionTitle(s, "The path forward", "From testnet proof to production rails", 9, "The next milestone is concrete: fund the vault and complete the first end-to-end swap.");
  const milestones = [
    ["NOW", "Sepolia stack", "Contracts deployed, manifest wired, router trust configured."],
    ["NEXT", "Fund the demo", "Acquire Sepolia USDC, mint test hTBILL, deposit both tokens, rebalance vault."],
    ["THEN", "Production router", "Replace the test router with a reviewed application or Universal Router integration."],
    ["SCALE", "Market controls", "Harden oracle attestations, automate keepers, and extend compliance across assets."],
  ];
  milestones.forEach(([tag, head, body], i) => {
    const x = 64 + i * 286;
    const fill = i === 0 ? C.mint : i === 1 ? C.goldLight : i === 2 ? C.coralLight : C.white;
    box(s, x, 244, 250, 220, fill, i === 3 ? C.line : "none", 18);
    text(s, tag, x + 22, 270, 200, 20, 12, C.forest, { bold: true });
    text(s, head, x + 22, 312, 200, 32, 22, C.forest, { bold: true });
    text(s, body, x + 22, 364, 200, 74, 15, C.ink, { lineSpacing: 1.08 });
    if (i < 3) rule(s, x + 250, 354, 36, C.forest, 2);
  });
  text(s, "The product is already testable. Funding and production hardening are the bridge to real market use.", 64, 548, 1080, 32, 23, C.forest, { bold: true });
  note(s, "Sources: current repository state, deployments/11155111.json, and the documented zero-liquidity Sepolia state. Production router and oracle hardening are roadmap items, not completed features.");
}

// 10. Close
{
  const s = presentation.slides.add();
  s.background.fill = C.forest;
  text(s, "HARVESTGUARD", 72, 66, 420, 24, 12, C.green, { bold: true });
  text(s, "Make compliant RWA\nliquidity usable.", 72, 156, 700, 148, 52, C.white, { bold: true, lineSpacing: 0.9 });
  text(s, "A live Uniswap v4 hook, a working operator console,\nand a clear path from testnet proof to production rails.", 76, 354, 620, 64, 20, "#D7E6D9", { lineSpacing: 1.08 });
  box(s, 76, 506, 520, 82, C.green, "none", 18);
  text(s, "Next proof point: fund the Sepolia vault and execute the first end-to-end swap.", 100, 528, 472, 38, 18, C.forest, { bold: true, valign: "middle" });
  text(s, "github.com/ukangaekom/harvestguard", 76, 654, 500, 22, 13, "#B9CCBC");
  text(s, "10", 1190, 682, 26, 18, 11, C.green, { bold: true, align: "right" });
  note(s, "Project source: repository README.md and current deployment manifest. GitHub repository shown as provided by the project context.");
}

const candidatePath = path.join(TMP_DIR, "harvestguard-pitch-candidate.pptx");
await (await PresentationFile.exportPptx(presentation)).save(candidatePath);

const montage = await presentation.export({ format: "webp", montage: true, scale: 1 });
await fs.writeFile(path.join(TMP_DIR, "harvestguard-pitch-montage.webp"), new Uint8Array(await montage.arrayBuffer()));
for (let i = 0; i < presentation.slides.items.length; i++) {
  const preview = await presentation.export({ slide: presentation.slides.items[i], format: "png", scale: 1 });
  await fs.writeFile(path.join(TMP_DIR, `slide-${String(i + 1).padStart(2, "0")}.png`), new Uint8Array(await preview.arrayBuffer()));
}

const requirements = {
  explicitTotalSlideCount: 10,
  requiredNativeTableOwnerSlides: [6],
  requiredNativeChartOwnerSlides: [],
  fontPolicy: { basis: "design", families: [FONT] },
};
const stagingDir = path.join(WORKSPACE_DIR, ".codex-finalizer-pitch");
await fs.mkdir(stagingDir, { recursive: true });
const finalResult = await finalizePresentation({
  ...requirements,
  workspaceDir: WORKSPACE_DIR,
  candidatePath,
  finalPath: FINAL_PPTX,
  pythonExecutable: "/home/ekomabasi/.cache/codex-runtimes/codex-primary-runtime/dependencies/python/bin/python3.12",
  integrityValidatorPath: path.join(SKILL_DIR, "container_tools/inspect_presentation_package_integrity.py"),
  layoutValidatorPath: path.join(SKILL_DIR, "container_tools/inspect_presentation_layout_geometry.py"),
  layoutArgs: ["--expected-slide-size-emu", "12192000,6858000", "--validate-bullet-geometry", "--validate-heading-fit", "--require-native-table-slide", "6"],
  requiredNativeTableOwnerSlides: [6],
  fontPolicy: { basis: "design", families: [FONT] },
  verifyArtifactToolImport: true,
  receiptPath: path.join(stagingDir, `harvestguard-pitch-${path.basename(FINAL_PPTX)}.validation.json`),
});
console.log(JSON.stringify({ candidatePath, finalPath: FINAL_PPTX, font: FONT, finalResult }, null, 2));
