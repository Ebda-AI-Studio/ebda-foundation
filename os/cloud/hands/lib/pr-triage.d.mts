// Types for the brain (TypeScript) importing the shared PR triage.
export interface TriageStatus { context?: string; state?: string; creator?: { login?: string } | null }
export interface TriagePr {
  number: number;
  head: string;
  headSha: string;
  sameRepo: boolean;
  isDraft: boolean;
  inQueue?: boolean;
  author: { login?: string; bot: boolean };
  labels: string[];
  files: string[];
  filesTotal: number;
  mergeable: string;
  checks: Array<{ name?: string; context?: string; status?: string; conclusion?: string | null; state?: string; at?: string }>;
  comments: Array<{ author?: { login?: string } | null; body?: string }>;
  statuses: TriageStatus[];
}
export type TriageResult = { job: true; state: 'conflicting' | 'failed-checks'; touches: string[]; ask: boolean; failed: string[] } | { job: false; why: string; wait?: boolean };
export declare const MAX_PR_FILES: number;
export declare function triagePr(pr: TriagePr, opts?: { logins?: string[] }): TriageResult;
export declare function touchesOf(paths?: string[], labels?: string[]): string[];
