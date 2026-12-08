import { StatusCard, type Status } from '../components/status-card';

const states: Status[] = ['idle', 'loading', 'empty', 'error'];

const titles: Record<Status, string> = {
  idle: 'Idle',
  loading: 'Loading',
  empty: 'Empty',
  error: 'Error',
};

export default function Page() {
  return (
    <main className="mx-auto flex min-h-screen w-full max-w-3xl flex-col gap-6 bg-background p-6 text-foreground">
      <header className="flex flex-col gap-1">
        <h1 className="text-2xl font-semibold">onePress UI sample</h1>
        <p className="text-sm text-muted-foreground">
          A minimal React reference with four states, semantic tokens and accessible controls.
        </p>
      </header>

      {states.map((status) => (
        <StatusCard
          key={status}
          status={status}
          title={titles[status]}
          description="Switch the status prop to render each state."
          onRetry={() => undefined}
        />
      ))}
    </main>
  );
}
