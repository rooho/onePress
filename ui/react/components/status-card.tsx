export type Status = 'idle' | 'loading' | 'empty' | 'error';

export interface StatusCardProps {
  status: Status;
  title: string;
  description?: string;
  onRetry?: () => void;
}

const stateCopy: Record<Status, string> = {
  idle: 'Ready when you are.',
  loading: 'Loading the latest data.',
  empty: 'Nothing here yet. Create the first item to continue.',
  error: 'Something went wrong. Try again or contact support.',
};

/**
 * Reference component: every state is switchable through `status`.
 * Only semantic Tailwind tokens are used (no raw hex/rgb/hsl, no inline style,
 * no arbitrary pixel values), so light and dark themes come from CSS variables.
 */
export function StatusCard({ status, title, description, onRetry }: StatusCardProps) {
  return (
    <section
      aria-labelledby="status-card-title"
      className="flex flex-col gap-4 rounded-xl border border-border bg-card p-6 text-card-foreground"
    >
      <header className="flex items-start justify-between gap-4">
        <div className="flex flex-col gap-1">
          <h2 id="status-card-title" className="text-lg font-semibold text-foreground">
            {title}
          </h2>
          {description ? (
            <p className="text-sm text-muted-foreground">{description}</p>
          ) : null}
        </div>
        <button
          type="button"
          aria-label="Refresh status"
          onClick={onRetry}
          className="inline-flex size-11 shrink-0 items-center justify-center rounded-md border border-border bg-background text-foreground transition-colors hover:bg-accent hover:text-accent-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring disabled:cursor-not-allowed disabled:opacity-50"
        >
          <svg
            aria-hidden="true"
            viewBox="0 0 24 24"
            fill="none"
            stroke="currentColor"
            strokeWidth={2}
            strokeLinecap="round"
            strokeLinejoin="round"
            className="size-5"
          >
            <path d="M21 12a9 9 0 1 1-3-6.7" />
            <path d="M21 4v5h-5" />
          </svg>
        </button>
      </header>

      <div aria-live="polite" className="min-h-24">
        {status === 'loading' ? (
          <div aria-busy="true" aria-label="Loading content" className="flex flex-col gap-3">
            <div className="h-4 w-2/3 animate-pulse rounded bg-muted" />
            <div className="h-4 w-full animate-pulse rounded bg-muted" />
            <div className="h-11 w-32 animate-pulse rounded bg-muted" />
          </div>
        ) : null}

        {status === 'idle' ? (
          <p className="text-sm text-muted-foreground">{stateCopy.idle}</p>
        ) : null}

        {status === 'empty' ? (
          <div className="flex flex-col items-start gap-3">
            <p className="text-sm text-muted-foreground">{stateCopy.empty}</p>
            <button
              type="button"
              className="inline-flex h-11 items-center justify-center rounded-md bg-primary px-4 text-sm font-medium text-primary-foreground transition-colors hover:bg-primary/90 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
            >
              Create item
            </button>
          </div>
        ) : null}

        {status === 'error' ? (
          <div role="alert" className="flex flex-col items-start gap-3">
            <p className="text-sm text-destructive">{stateCopy.error}</p>
            <button
              type="button"
              aria-label="Retry loading"
              onClick={onRetry}
              className="inline-flex h-11 items-center justify-center rounded-md border border-border bg-background px-4 text-sm font-medium text-foreground transition-colors hover:bg-accent hover:text-accent-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
            >
              Retry
            </button>
          </div>
        ) : null}
      </div>

      <form className="flex flex-col gap-2" onSubmit={(event) => event.preventDefault()}>
        <label htmlFor="status-filter" className="text-sm font-medium text-foreground">
          Filter by status
        </label>
        <input
          id="status-filter"
          name="status-filter"
          type="search"
          placeholder="Type a status"
          className="h-11 rounded-md border border-input bg-background px-3 text-sm text-foreground placeholder:text-muted-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
        />
      </form>
    </section>
  );
}

export default StatusCard;
