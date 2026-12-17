import { z } from "zod";

export const DefectSchema = z.object({
  id: z.string(),
  severity: z.enum(["blocker", "major", "minor"]),
  /** Where the requirement comes from, e.g. "Done when", "standing constraint", "static check". */
  source: z.string(),
  file: z.string().optional(),
  line: z.number().int().positive().optional(),
  observed: z.string(),
  expected: z.string(),
  repro: z.string(),
});
export type Defect = z.infer<typeof DefectSchema>;

export const CriterionSchema = z.object({
  criterion: z.string(),
  status: z.enum(["pass", "fail", "unverifiable"]),
  /** Command output, file:line, or the reason it cannot be verified here. */
  evidence: z.string(),
});

export const CheckRunSchema = z.object({
  command: z.string(),
  exitCode: z.number().int(),
  summary: z.string(),
});

export const QeReportSchema = z.object({
  storyId: z.string(),
  verdict: z.enum(["PASS", "FAIL", "BLOCKED_ON_GATE"]),
  /** Open decision or external dependency the work ran into. Required for BLOCKED_ON_GATE. */
  gateId: z.string().optional(),
  criteria: z.array(CriterionSchema),
  checksRun: z.array(CheckRunSchema),
  defects: z.array(DefectSchema),
});
export type QeReport = z.infer<typeof QeReportSchema>;

export const PrReportSchema = z
  .object({
    status: z.enum(["created", "existing", "failed"]),
    url: z.string().min(1).optional(),
    title: z.string().optional(),
    error: z.string().optional(),
  })
  .superRefine((value, ctx) => {
    if (value.status !== "failed" && !value.url) {
      ctx.addIssue({ code: "custom", message: "url is required unless status is failed" });
    }
  });
export type PrReport = z.infer<typeof PrReportSchema>;

/** Extract the last fenced ```json block (or the last bare JSON object) from agent text. */
export function extractJson(text: string): unknown {
  const fenced = [...text.matchAll(/```(?:json)?\s*\n([\s\S]*?)```/g)];
  for (let i = fenced.length - 1; i >= 0; i--) {
    const body = fenced[i]?.[1];
    if (!body) continue;
    try {
      return JSON.parse(body);
    } catch {
      /* try the previous block */
    }
  }
  const start = text.lastIndexOf('{"storyId"');
  if (start >= 0) {
    try {
      return JSON.parse(text.slice(start));
    } catch {
      /* fall through */
    }
  }
  throw new Error("no JSON report found in QE output");
}

export function parseQeReport(text: string): QeReport {
  return QeReportSchema.parse(extractJson(text));
}

export function parsePrReport(text: string): PrReport {
  try {
    return PrReportSchema.parse(extractJson(text));
  } catch {
    const start = text.lastIndexOf("{");
    if (start >= 0) {
      try {
        return PrReportSchema.parse(JSON.parse(text.slice(start)));
      } catch {
        /* fall through */
      }
    }
    throw new Error("no JSON report found in PR agent output");
  }
}

/** A report only counts as PASS when nothing blocking is left in it. */
export function isEffectivePass(report: QeReport): boolean {
  if (report.verdict !== "PASS") return false;
  if (report.criteria.some((c) => c.status === "fail")) return false;
  if (report.checksRun.some((c) => c.exitCode !== 0)) return false;
  return !report.defects.some((d) => d.severity !== "minor");
}
