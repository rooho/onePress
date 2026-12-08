<script setup lang="ts">
import StatusCard from './components/StatusCard.vue';

type Status = 'idle' | 'loading' | 'empty' | 'error';

const states: Status[] = ['idle', 'loading', 'empty', 'error'];

const titles: Record<Status, string> = {
  idle: 'Idle',
  loading: 'Loading',
  empty: 'Empty',
  error: 'Error',
};
</script>

<template>
  <main class="mx-auto flex min-h-screen w-full max-w-3xl flex-col gap-6 bg-background p-6 text-foreground">
    <header class="flex flex-col gap-1">
      <h1 class="text-2xl font-semibold">onePress UI sample</h1>
      <p class="text-sm text-muted-foreground">
        A minimal Vue reference with four states, semantic tokens and accessible controls.
      </p>
    </header>

    <StatusCard
      v-for="status in states"
      :key="status"
      :status="status"
      :title="titles[status]"
      description="Switch the status prop to render each state."
      @retry="() => undefined"
    />
  </main>
</template>
