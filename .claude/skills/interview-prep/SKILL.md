---
name: interview-prep
description: Walk Ahmed through a file or section of the exercise and quiz him on it, so he can explain every decision in the interview. Use when he asks to review, understand, rehearse or be quizzed on any part of the repo.
---

# Interview prep

The brief forbids submitting work you don't understand, and the interview
will probe the reasoning. This skill checks understanding; it does not
write new code.

## Steps

1. Ask which section or file (default: all four sections, one at a time).
2. Read the file(s). Explain the design in 5–8 plain bullets: **what** it
   does, **why** this option, **what was rejected**, and **the trade-off**.
3. Ask 3–5 questions, one at a time, the way a reviewer would. Mix:
   - *Why* questions ("Why scan before push instead of after?")
   - *What if* questions ("What breaks if the DX link fails?")
   - *Debug* questions ("The rollout hangs at 1/2 ready. What do you check?")
   - *Trade-off* questions ("Why not a private AKS cluster?")
4. After each answer, say what was right, what was missing, and give a
   model answer in 2–3 sentences. Point to the exact file and line.
5. End with a short list of topics to revise.

## Question bank (starting points)

- **S1:** multi-stage build and image size; cache mounts vs layer cache;
  OIDC federated credential subjects; why the deploy identity is
  namespace-scoped; deploy by digest; how the smoke test proves the new
  version is live.
- **S2:** fixable vs unfixed CVE policy; why Actions are pinned by SHA;
  Pod Security `restricted`; default-deny NetworkPolicy and how probes
  still work; what the 16 Checkov skips are and why each is acceptable.
- **S3:** DX + ER vs VPN; why pod CIDRs are not routed; DNS forwarding path
  step by step; why traffic must pass the firewall both ways; encryption
  on a private link.
- **S4:** burn-rate maths (14.4× = 2% of the budget in 1 h); why two windows;
  the traffic guard; exemplars; the ordered list of latency-spike hypotheses.
