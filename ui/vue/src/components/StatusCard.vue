<script setup lang="ts">
import { computed } from 'vue';

type Status = 'idle' | 'loading' | 'empty' | 'error';

const props = withDefaults(
  defineProps<{
    status: Status;
    title: string;
    description?: string;
  }>(),
  { description: '' },
);

const emit = defineEmits<{ retry: [] }>();

// Maps onto Reka UI primitives without importing them: the card is a plain
// `div` region, the action is a native button, and loading uses aria-busy.
// Reka UI names kept in comments for adapter parity: CardRoot / CardHeader / CardContent.
const stateCopy = computed<Record<Status, string>>(() => ({
  idle: 'Ready when you are.',
  loading: 'Loading the latest data.',
  empty: 'Nothing here yet. Create the first item to continue.',
  error: 'Something went wrong. Try again or contact support.',
}));
</script>

<template>
  <section
    aria-labelledby="status-card-title"
    class="flex flex-col gap-4 rounded-xl border border-border bg-card p-6 text-card-foreground"
  >
    <header class="flex items-start justify-between gap-4">
      <div class="flex flex-col gap-1">
        <h2 id="status-card-title" class="text-lg font-semibold text-foreground">
          {{ props.title }}
        </h2>
        <p v-if="props.description" class="text-sm text-muted-foreground">
          {{ props.description }}
        </p>
      </div>
      <button
        type="button"
        aria-label="Refresh status"
        class="inline-flex size-11 shrink-0 items-center justify-center rounded-md border border-border bg-background text-foreground transition-colors hover:bg-accent hover:text-accent-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
        @click="emit('retry')"
      >
        <svg
          aria-hidden="true"
          viewBox="0 0 24 24"
          fill="none"
          stroke="currentColor"
          stroke-width="2"
          stroke-linecap="round"
          stroke-linejoin="round"
          class="size-5"
        >
          <path d="M21 12a9 9 0 1 1-3-6.7" />
          <path d="M21 4v5h-5" />
        </svg>
      </button>
    </header>

    <div aria-live="polite" class="min-h-24">
      <div
        v-if="props.status === 'loading'"
        aria-busy="true"
        aria-label="Loading content"
        class="flex flex-col gap-3"
      >
        <div class="h-4 w-2/3 animate-pulse rounded bg-muted" />
        <div class="h-4 w-full animate-pulse rounded bg-muted" />
        <div class="h-11 w-32 animate-pulse rounded bg-muted" />
      </div>

      <p v-else-if="props.status === 'idle'" class="text-sm text-muted-foreground">
        {{ stateCopy.idle }}
      </p>

      <div v-else-if="props.status === 'empty'" class="flex flex-col items-start gap-3">
        <p class="text-sm text-muted-foreground">{{ stateCopy.empty }}</p>
        <button
          type="button"
          class="inline-flex h-11 items-center justify-center rounded-md bg-primary px-4 text-sm font-medium text-primary-foreground transition-colors hover:bg-primary/90 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
        >
          Create item
        </button>
      </div>

      <div v-else-if="props.status === 'error'" role="alert" class="flex flex-col items-start gap-3">
        <p class="text-sm text-destructive">{{ stateCopy.error }}</p>
        <button
          type="button"
          aria-label="Retry loading"
          class="inline-flex h-11 items-center justify-center rounded-md border border-border bg-background px-4 text-sm font-medium text-foreground transition-colors hover:bg-accent hover:text-accent-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
          @click="emit('retry')"
        >
          Retry
        </button>
      </div>
    </div>

    <form class="flex flex-col gap-2" @submit.prevent>
      <label for="status-filter" class="text-sm font-medium text-foreground">
        Filter by status
      </label>
      <input
        id="status-filter"
        name="status-filter"
        type="search"
        placeholder="Type a status"
        class="h-11 rounded-md border border-input bg-background px-3 text-sm text-foreground placeholder:text-muted-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
      />
    </form>
  </section>
</template>
