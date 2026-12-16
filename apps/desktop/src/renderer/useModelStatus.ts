import { useEffect, useState } from 'react';
import type { ModelStatus } from '@open-flow/shared';

export function useModelStatus(): ModelStatus | null {
  const [status, setStatus] = useState<ModelStatus | null>(null);
  useEffect(() => {
    let receivedUpdate = false;
    const unsubscribe = window.openFlow.models.onStatus((next) => {
      receivedUpdate = true;
      setStatus(next);
    });
    void window.openFlow.models.status().then((next) => {
      if (!receivedUpdate) setStatus(next);
    });
    return () => {
      receivedUpdate = true;
      unsubscribe();
    };
  }, []);
  return status;
}
