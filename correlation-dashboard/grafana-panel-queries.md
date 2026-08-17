# Grafana Panel Queries — Phase 3 Part 6

## Correlated Attack Timeline (Logs panel)
Combines Suricata, Zeek, and Cowrie into one chronological stream:
{job=~"suricata|zeek|cowrie"}

## Suricata Alert Volume (Time series panel)
Counts Suricata alert events per minute, useful for spotting attack spikes:
sum(count_over_time({job="suricata"} | json | event_type="alert" [1m]))
