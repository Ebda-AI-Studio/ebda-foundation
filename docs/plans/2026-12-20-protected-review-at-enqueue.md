# Revalidate protected review at enqueue

Expose an opt-in path for a consumer with a reviewed, GitHub-native provenance policy. On each otherwise-green poll, read the existing review verdict on the exact PR head. If the verdict claims protected review, execute the consumer verifier from the immutable default-branch commit and require fresh signed-author and independent-review evidence. Hold the merge if the head, policy or approval moved.

Keep red-main handling, explicit green CI, exact owner approval, the legacy author/reviewer checks and queue pin. Only fresh protected evidence replaces the legacy session-trailer check. The default remains the existing path. Store opts in separately through its reviewed wrapper.
