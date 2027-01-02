import { z } from 'zod';
import { callNeovim } from '../rpc.js';

const callerSchema = z.object({
  from_bufnr: z.number().int().positive(),
  rpc_port: z.number().optional(),
});

const taskSchema = z
  .object({
    id: z.string().min(1),
    title: z.string().min(1),
    brief: z.string().min(1),
    depends_on: z.array(z.string().min(1)).nullish(),
    workspace: z.string().nullish(),
    repo: z.string().nullish(),
    read_only: z.boolean().nullish(),
    base: z.string().nullish(),
    agent: z.string().nullish(),
    model: z.string().nullish(),
    effort: z.string().nullish(),
    profile: z.string().nullish(),
  })
  .strict();

const planSchema = callerSchema
  .extend({
    tasks: z.array(taskSchema).optional(),
    cancel: z.array(z.string().min(1)).optional(),
  })
  .refine((plan) => (plan.tasks?.length ?? 0) + (plan.cancel?.length ?? 0) > 0, {
    message: 'Pass at least one task to add or one id to cancel',
  });

const reportSchema = callerSchema.extend({
  status: z.enum(['done', 'blocked', 'failed']),
  summary: z.string().min(1),
});

function asText(result: unknown) {
  return { content: [{ type: 'text', text: JSON.stringify(result, null, 2) }] };
}

export async function handleProjectPlan(args: unknown) {
  const { rpc_port, ...params } = planSchema.parse(args);
  return asText(await callNeovim('project_plan', params, rpc_port));
}

export async function handleProjectStatus(args: unknown) {
  const { rpc_port, ...params } = callerSchema.parse(args);
  return asText(await callNeovim('project_status', params, rpc_port));
}

export async function handleProjectReport(args: unknown) {
  const { rpc_port, ...params } = reportSchema.parse(args);
  return asText(await callNeovim('project_report', params, rpc_port));
}
