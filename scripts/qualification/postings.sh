# The synthetic release seed imports twenty invoices through the real policy queue.
wait_for_qualification_postings() {
  local expected=20 deadline=$((SECONDS + 180)) posted
  while true; do
    posted=$("$@" exec -T db psql -XAt -v ON_ERROR_STOP=1 -U postgres -d backfill \
      -c "SELECT count(*) FROM finance_journal_entries WHERE status = 'posted'") || return 1
    if [[ ! $posted =~ ^[0-9]+$ ]]; then
      echo "Could not read the posted journal count." >&2
      return 1
    fi
    if [[ $posted == "$expected" ]]; then return 0; fi
    if (( posted > expected || SECONDS >= deadline )); then break; fi
    sleep 1
  done

  echo "Journal posting check failed: $posted posted, expected $expected." >&2
  "$@" exec -T db psql -X -v ON_ERROR_STOP=1 -U postgres -d backfill >&2 <<'SQL'
SELECT status AS journal_status, count(*) FROM finance_journal_entries GROUP BY status ORDER BY status;
SELECT state AS job_state, attempt, count(*) FROM oban_jobs WHERE worker = 'Backfill.Workers.RunPoliciesWorker'
  GROUP BY state, attempt ORDER BY state, attempt;
SELECT status AS policy_status, count(*) FROM policy_runs GROUP BY status ORDER BY status;
SQL
  return 1
}
