# Rilevamento di pale danneggiate dai log di volo di un esarotore

Progetto d'esame di Manutenzione preventiva per la robotica e l'automazione intelligente (UNIVPM, a.a. 2026/27).

Obiettivo: distinguere voli con pale sane da voli con una pala danneggiata, a partire dai log PX4 (ULog) di un esarotore F550 con Pixhawk 6X.

## Struttura

- `src/`: script MATLAB.
- `analisi_dataset.m`: analisi preliminare del dataset e scelte che ne derivano.
- `raw_data/`: registro dei voli (`registro_voli.csv`) e README delle sessioni.
- `results/`: una sottocartella per script, con tabelle CSV e figure PNG.
- `docs/analisi-dataset/`: documento LaTeX che commenta i risultati dell'analisi del dataset.
- `docs/revisioni/revisione_0N/`: materiale LaTeX di ogni revisione.
- `docs/relazione/`: relazione finale in LaTeX.

## Requisiti

MATLAB R2026b con UAV Toolbox, Signal Processing Toolbox, Statistics and Machine Learning Toolbox e Predictive Maintenance Toolbox.

## Uso

1. Copiare le cartelle delle sessioni (`2026-05-27`, `2026-06-04`, `2026-06-05`, `2026-06-12`) in `raw_data/`.
2. Dalla cartella del progetto: `run('src/analisi_dataset.m')`. I risultati vanno in `results/analisi_dataset/`.

=== WORK IN PROGRESS! ===
