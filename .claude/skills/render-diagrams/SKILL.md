---
name: render-diagrams
description: Check that every Mermaid diagram in docs/*.md renders and re-export docs/network-diagram.mmd/.png. Use whenever a Mermaid block in the docs changes.
---

# Render diagrams

Diagrams are Mermaid (a documented deviation from draw.io in the README).
GitHub renders them in Markdown; the brief also asks for a PNG, so the
network topology is exported.

## Steps

1. Install the CLI once: `npm i -g @mermaid-js/mermaid-cli`
   (in a container without a sandbox, pass a Puppeteer config with
   `{"args":["--no-sandbox"]}` via `-p`).
2. Extract and render every block, so a syntax error anywhere fails:
   ```bash
   python3 - <<'EOF'
   import re, pathlib, subprocess
   for md in pathlib.Path("docs").glob("*.md"):
       if md.name == "SOLUTION.md":
           continue  # generated copy of the other docs
       for i, block in enumerate(re.findall(r"```mermaid\n(.*?)```", md.read_text(), re.S)):
           src = pathlib.Path(f"/tmp/{md.stem}-{i}.mmd"); src.write_text(block)
           subprocess.run(["mmdc", "-q", "-i", str(src), "-o", str(src.with_suffix(".png")), "-b", "white", "-s", "2"], check=True)
           print("ok:", md.name, "block", i)
   EOF
   ```
3. Refresh the committed topology export (first block of network-design.md):
   ```bash
   cp /tmp/network-design-0.mmd docs/network-diagram.mmd
   mmdc -q -i docs/network-diagram.mmd -o docs/network-diagram.png -b white -s 2
   ```
4. Open the PNG and check it is readable (labels not overlapping, CIDRs
   visible). Then run `build-solution-doc`.
