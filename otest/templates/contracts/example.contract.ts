import { z } from 'zod';

export const exampleResponse = z.object({
  id: z.string().min(1),
  status: z.enum(['ok', 'empty', 'error']),
  data: z.unknown()
});

export type ExampleResponse = z.infer<typeof exampleResponse>;
