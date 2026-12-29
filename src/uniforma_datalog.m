%% uniforma_datalog.m
% Uniformazione del datalog in frequenza di campionamento (revisione del 4/01/2027).
%
% Per ogni volo lo script porta su una griglia comune a 1 kHz, con gli stessi
% istanti per tutti i segnali:
%   - giroscopio e accelerometro grezzi (sensor_gyro_fifo, sensor_accel_fifo,
%     circa 7895 campioni al secondo);
%   - giri, corrente e tensione dei motori (esc_status, circa 60 aggiornamenti
%     al secondo per ESC);
%   - comandi ai motori (actuator_motors, circa 900 campioni al secondo).
% Sezioni:
%   1. elenco dei voli;
%   2. uniformazione di ogni volo, con i controlli per volo;
%   3. riepilogo su tutti i voli e confronto con analisi_dataset.m;
%   4. figure su due voli di esempio.
%
% Uso: dalla cartella del progetto (uav-propeller-fault-detection),
%      run('src/uniforma_datalog.m').
% Ingressi: raw_data/registro_voli.csv e raw_data/<sessione>/<volo>.ulg.
% Uscite:   processed_data/uniforma_datalog/<sessione>_<volo>.mat, uno per volo,
%           con la timetable 'dati' (1000 righe al secondo) e la struttura
%           'info'. Non sono versionati: si rigenerano con questo script.
%           results/uniforma_datalog/: tabelle CSV numerate per sezione, figure
%           PNG, 0_dizionario_colonne.csv (colonne delle tabelle) e
%           0_variabili_datalog.csv (variabili della timetable 'dati').
% Le esecuzioni successive ripartono dai .mat già prodotti finché non cambiano
% i parametri o cfg.versione; per rifare comunque tutti i voli: cfg.ricalcola = true.

%% 0. Impostazioni
clear; clc; close all;

percorso = mfilename('fullpath');
if isempty(percorso)
    cfg.root = pwd;                       % esecuzione per sezioni: cartella corrente = cartella del progetto
else
    cfg.root = fileparts(fileparts(percorso));
end
cfg.dati      = fullfile(cfg.root, 'raw_data');
cfg.risultati = fullfile(cfg.root, 'results', 'uniforma_datalog');
cfg.uscita    = fullfile(cfg.root, 'processed_data', 'uniforma_datalog');
cfg.usoBase   = "nucleo_hover";          % voli su cui si è sviluppato il metodo: indicatori e figure sono su questi
cfg.uso       = [cfg.usoBase "hover_payload" "traiettoria"];   % voli da uniformare
cfg.esempi    = ["2026-05-27" "13_56_40.ulg";     % pale sane
                 "2026-05-27" "16_07_29.ulg"];    % pala di M1 danneggiata al 10%
cfg.fs           = 1000;    % Hz, frequenza comune: Nyquist a 500 Hz, sopra 1x, 2x e 3x dei rotori (circa 100, 200, 300 Hz)
cfg.fPassa       = 400;     % Hz, fin qui il filtro anti-aliasing lascia passare il segnale
cfg.fFerma       = 500;     % Hz, da qui in su lo attenua: è la frequenza di Nyquist della griglia
cfg.ripple       = 0.01;    % dB, oscillazione ammessa nella banda passante
cfg.attenuazione = 60;      % dB, attenuazione minima sopra cfg.fFerma (con filtfilt diventa 120 dB)
cfg.maxRiempiti  = 2;       % pacchetti FIFO: i buchi fino a questa lunghezza si riempiono, i più lunghi restano vuoti
cfg.riempimento  = 'pchip'; % interpolazione con cui si riempiono i buchi corti
cfg.sogliaBuco   = 3;       % ESC e comandi: un intervallo oltre 3 volte quello tipico è un buco
cfg.sogliaVolo   = 0.7;     % hover: stessa regola di analisi_dataset.m
cfg.margine      = 5;       % s
cfg.durataMax    = 60;      % s
cfg.bandaControllo   = [60 350];   % Hz, banda dei controlli sugli spettri: 1x, 2x e 3x dei rotori
cfg.spostamentoProva = 0.0173;     % s, spostamento dei buchi nella prova di riempimento
cfg.versione  = 3;          % da aumentare quando cambia uniformaVolo: i .mat vecchi non valgono più
cfg.ricalcola = false;
cfg.soloEsempi = false;     % true: solo i due voli di esempio, per una prima prova veloce

parametri = [cfg.versione cfg.fs cfg.fPassa cfg.fFerma cfg.ripple cfg.attenuazione cfg.maxRiempiti ...
             cfg.sogliaBuco cfg.sogliaVolo cfg.margine cfg.durataMax cfg.bandaControllo cfg.spostamentoProva ...
             double(cfg.riempimento)];

if ~isfolder(cfg.risultati), mkdir(cfg.risultati); end
if ~isfolder(cfg.uscita), mkdir(cfg.uscita); end

%% 1. Elenco dei voli
% I 35 hover di analisi_dataset.m (nucleo_hover) e, dal 29/12, gli hover con
% payload e le traiettorie. Servono perché dopo il 27/05 gli hover a pale sane
% sono solo 2 contro 19 danneggiati (sezione 4 di estrai_feature.m): il
% classificatore potrebbe riconoscere la data al posto del danno.

fileReg = fullfile(cfg.dati, 'registro_voli.csv');
opts = detectImportOptions(fileReg, 'Delimiter', ',');
testo = ["sessione" "file" "tipo_volo" "motore_danneggiato" "payload" "vento_kmh" "uso_proposto" "nota"];
opts = setvartype(opts, testo, 'string');
opts = setvartype(opts, ["classe_pct" "durata_s"], 'double');
reg = readtable(fileReg, opts);
for v = testo
    reg.(v)(ismissing(reg.(v))) = "";
end
hov = reg(ismember(reg.uso_proposto, cfg.uso), :);
fprintf('\n=== 1. Voli da uniformare ===\n');
for v = cfg.uso
    fprintf('Voli con uso_proposto = %s: %d\n', v, nnz(hov.uso_proposto == v));
end
if cfg.soloEsempi
    hov = hov(ismember(hov.sessione + "/" + hov.file, cfg.esempi(:, 1) + "/" + cfg.esempi(:, 2)), :);
    fprintf('Prova veloce: solo i %d voli di esempio.\n', height(hov));
end

%% 2. Uniformazione di ogni volo
% Perché serve. I segnali del log arrivano a frequenze diverse e con istanti
% diversi: i FIFO a circa 7895 campioni al secondo, scanditi dall'orologio del
% sensore; i comandi ai motori a circa 900 al secondo e gli ESC a circa 60,
% scanditi dall'orologio del controllore e con buchi. Per calcolare feature su
% finestre comuni (e per il Diagnostic Feature Designer) serve una sola tabella
% per volo, con tutti i segnali sugli stessi istanti.
%
% Perché 1 kHz. Con fs = 1000 Hz la frequenza più alta rappresentabile (Nyquist)
% è fs/2 = 500 Hz: bastano per la 1x, la 2x e la 3x dei rotori (sezione 5 di
% analisi_dataset.m). Scendere da 7895 Hz a 1000 Hz senza precauzioni farebbe
% ricadere le componenti sopra 500 Hz a frequenze false dentro la banda utile
% (aliasing); per questo prima si filtra con un passa basso (anti-aliasing).
%
% I passi per un volo (funzione uniformaVolo in fondo al file):
%   1. FIFO: ogni pacchetto contiene 8 campioni consecutivi del sensore. Si
%      numerano i pacchetti contando anche quelli persi e si stima l'orologio
%      del sensore con una retta dei minimi quadrati tra numero del campione e
%      istante del pacchetto: la pendenza è il periodo di campionamento vero
%      (la "frequenza propria" del modulo di acquisizione), l'intercetta colloca
%      la sequenza sull'orologio del controllore; la deriva lenta tra i due
%      orologi (scarti dalla retta che variano piano) si aggiunge agli istanti;
%   2. i buchi corti (fino a cfg.maxRiempiti pacchetti, tipici dell'accelero-
%      metro) si riempiono interpolando; quelli lunghi (interruzioni del log)
%      restano vuoti (NaN);
%   3. filtro passa basso FIR applicato con filtfilt (in avanti e all'indietro:
%      nessun ritardo, così i segnali restano allineati nel tempo) su ogni
%      tratto continuo; si scartano i bordi dei tratti, dove il filtro non ha
%      dati veri da entrambi i lati;
%   4. interpolazione spline (polinomi cubici raccordati) sugli istanti della
%      griglia a 1 kHz;
%   5. ESC e comandi: interpolazione lineare sulla griglia (si aggiungono punti
%      intermedi, non serve un anti-aliasing), NaN dove il segnale ha un buco;
%   6. controlli: spettro prima e dopo l'uniformazione, prova sull'errore dovuto
%      al riempimento dei buchi, coerenza tra comandi e giri dei motori.

fprintf('\n=== 2. Uniformazione di ogni volo ===\n');
nV = height(hov);
righe = cell(nV, 1);
for i = 1:nV
    nome = hov.sessione(i) + "_" + erase(hov.file(i), ".ulg");
    fileMat = fullfile(cfg.uscita, nome + ".mat");
    fprintf('[%2d/%d] %s/%s ... ', i, nV, hov.sessione(i), hov.file(i));
    t0 = tic;
    info = [];
    if isfile(fileMat) && ~cfg.ricalcola
        c = load(fileMat, 'info');
        if isfield(c, 'info') && isfield(c.info, 'parametri') && isequal(c.info.parametri, parametri)
            info = c.info;
            fprintf('già uniformato\n');
        end
    end
    if isempty(info)
        try
            [dati, info] = uniformaVolo(fullfile(cfg.dati, hov.sessione(i), hov.file(i)), cfg);
            info.parametri = parametri;
            save(fileMat, 'dati', 'info');
            fprintf('ok (%.0f s)\n', toc(t0));
        catch err
            info = infoVuota();
            info.errore = string(err.message);
            fprintf('errore: %s\n', err.message);
        end
    end
    righe{i} = info;
end
clear dati

voli = [hov(:, {'sessione', 'file', 'uso_proposto', 'classe_pct', 'motore_danneggiato'}), ...
        struct2table(rmfield(vertcat(righe{:}), 'parametri'))];
ok = voli.errore == "";
if any(~ok)
    fprintf('Voli con errori:\n');
    disp(voli(~ok, {'sessione', 'file', 'errore'}));
end
disp(voli(:, {'sessione', 'file', 'fsGyr', 'mancantiGyr', 'mancantiAcc', 'nanGyrHover', 'nanAccHover', ...
              'motoriCoerenti', 'controlloGyr', 'controlloAcc', 'provaErroreAcc'}));
writetable(voli, fullfile(cfg.risultati, '1_voli.csv'));

bandaTesto = sprintf('%d e %d Hz', cfg.bandaControllo);
dizionario = {
    'sessione',          '-',        'cartella della sessione'
    'file',              '-',        'nome del file .ulg'
    'uso_proposto',      '-',        'tipo di volo nel registro: nucleo_hover, hover_payload o traiettoria'
    'classe_pct',        '%',        'danno della pala (0 = pale sane)'
    'motore_danneggiato','-',        'motore con la pala danneggiata (vuoto se sane)'
    'errore',            '-',        'messaggio di errore se il volo non è stato uniformato'
    'tInizio',           's',        'primo istante della griglia comune (tempo dall''accensione)'
    'tFine',             's',        'ultimo istante della griglia comune'
    'durata',            's',        'durata della griglia comune'
    'campioni',          'campioni', 'righe della griglia comune (1000 al secondo)'
    'fsGyr',             'Hz',       'frequenza di campionamento del giroscopio FIFO stimata con l''orologio del sensore (retta dei minimi quadrati)'
    'fsAcc',             'Hz',       'come sopra, accelerometro FIFO'
    'scartoMaxGyr',      'us',       'scarto massimo degli istanti dei pacchetti dalla sola retta dell''orologio, giroscopio'
    'derivaGyr',         'us',       'parte lenta dello scarto (mediana mobile su 1001 pacchetti, circa 1 s), dal minimo al massimo: deriva tra orologio del sensore e del controllore, corretta negli istanti dei campioni, giroscopio'
    'jitterGyr',         'us',       'parte veloce dello scarto (scarto meno parte lenta), scarto quadratico medio: irregolarità dei tempi registrati, giroscopio'
    'saltoMaxGyr',       'us',       'salto più grande dello scarto tra due pacchetti consecutivi (circa 1000 us = pacchetto numerato male), giroscopio'
    'scartoMaxAcc',      'us',       'come scartoMaxGyr, accelerometro'
    'derivaAcc',         'us',       'come derivaGyr, accelerometro'
    'jitterAcc',         'us',       'come jitterGyr, accelerometro'
    'saltoMaxAcc',       'us',       'come saltoMaxGyr, accelerometro'
    'mancantiGyr',       '%',        'campioni del giroscopio mancanti (pacchetti persi, comprese le interruzioni del log) sul totale atteso'
    'mancantiAcc',       '%',        'come sopra, accelerometro'
    'riempitiGyr',       '%',        sprintf('campioni del giroscopio ricostruiti nei buchi corti (fino a %d pacchetti)', cfg.maxRiempiti)
    'riempitiAcc',       '%',        'come sopra, accelerometro'
    'ordineFiltro',      '-',        'ordine del filtro anti-aliasing (numero di coefficienti meno 1), giroscopio'
    'nanGyr',            '%',        'istanti della griglia senza dato del giroscopio, intero log'
    'nanAcc',            '%',        'come sopra, accelerometro'
    'nanEsc',            '%',        'istanti della griglia in cui manca il dato ESC di almeno un motore'
    'nanCmd',            '%',        'istanti della griglia in cui manca il comando di almeno un motore'
    'inizioHover',       's',        'inizio della finestra di hover (stessa regola di analisi_dataset.m); nelle traiettorie è la parte centrale del volo, che comprende la traiettoria'
    'fineHover',         's',        'fine della finestra di hover'
    'nanGyrHover',       '%',        'come nanGyr, nella finestra di hover'
    'nanAccHover',       '%',        'come nanAcc, nella finestra di hover'
    'nanEscHover',       '%',        'come nanEsc, nella finestra di hover'
    'nanCmdHover',       '%',        'come nanCmd, nella finestra di hover'
    'riempitiAccHover',  '%',        'istanti della griglia vicini a un buco riempito dell''accelerometro, nella finestra di hover'
    'fsEsc',             'Hz',       'aggiornamenti al secondo della telemetria di ogni ESC, mediana dei sei motori'
    'fsCmd',             'Hz',       'campioni al secondo di actuator_motors registrati nel log'
    'motoriCoerenti',    'motori',   'motori il cui comando somiglia di più ai giri dello stesso motore (controllo delle etichette, 6 = tutti)'
    'controlloGyr',      'dB',       ['energia tra ' bandaTesto ' dopo l''uniformazione / energia del segnale grezzo, stesso tratto di hover, giroscopio']
    'controlloAcc',      'dB',       'come sopra, accelerometro'
    'provaErroreAcc',    'dB',       ['energia tra ' bandaTesto ' dell''errore dovuto al riempimento dei buchi corti / energia del segnale, accelerometro (prova con buchi aggiunti)']
    };
writetable(cell2table(dizionario, 'VariableNames', {'colonna', 'unita', 'descrizione'}), ...
    fullfile(cfg.risultati, '0_dizionario_colonne.csv'));

variabili = {
    'Time',              's',        'istante della griglia comune, sull''orologio del controllore (tempo dall''accensione)'
    'gyr_x, gyr_y, gyr_z', 'rad/s',  'velocità angolare dal giroscopio FIFO, filtrata sotto 400 Hz e ricampionata (assi come in sensor_gyro_fifo)'
    'acc_x, acc_y, acc_z', 'm/s^2',  'accelerazione dall''accelerometro FIFO, filtrata sotto 400 Hz e ricampionata (assi come in sensor_accel_fifo)'
    'rpm_M1 ... rpm_M6', 'RPM',      'giri dei motori come registrati dagli ESC (esc_rpm), interpolati linearmente'
    'corrente_M1 ... corrente_M6', 'A', 'corrente di ogni ESC (esc_current), interpolata linearmente'
    'tensione_esc',      'V',        'tensione media dei sei ESC (esc_voltage), interpolata linearmente'
    'cmd_M1 ... cmd_M6', '-',        'comando ai motori (actuator_motors, control 1-6), interpolato linearmente'
    'gyr_riempito',      '-',        'vero se l''istante è vicino a un buco corto del giroscopio riempito per interpolazione'
    'acc_riempito',      '-',        'vero se l''istante è vicino a un buco corto dell''accelerometro riempito per interpolazione'
    'NaN',               '-',        'nelle colonne numeriche: dato mancante (interruzione del log o tratto ai bordi di un buco)'
    };
writetable(cell2table(variabili, 'VariableNames', {'variabile', 'unita', 'descrizione'}), ...
    fullfile(cfg.risultati, '0_variabili_datalog.csv'));
fprintf('Datalog uniformati in %s (%d voli su %d).\n', cfg.uscita, nnz(ok), height(voli));

%% 3. Riepilogo su tutti i voli
% Le grandezze che dicono se l'uniformazione è riuscita: frequenza del sensore
% stimata, regolarità dei tempi dei pacchetti, dati mancanti, controlli sugli
% spettri, prova sul riempimento dei buchi e coerenza delle etichette dei
% motori. In fondo il confronto con le misure di analisi_dataset.m sugli stessi
% voli: frequenza dai pacchetti e finestra di hover devono coincidere.
% Il riepilogo è sui 35 hover di base; per gli altri voli si riportano i
% controlli che dicono se il metodo funziona anche lì.

fprintf('\n=== 3. Riepilogo ===\n');
base = voli.uso_proposto == cfg.usoBase;
w = voli(ok & base, :);
altri = voli(ok & ~base, :);
fprintf('Voli di base: %d\n', height(w));
mezzoPacchetto = 0.5 * 8 ./ w.fsGyr * 1e6;      % us: oltre questo scarto un pacchetto sarebbe numerato male
fprintf('Frequenza del sensore (orologio stimato), giroscopio: mediana %.2f Hz, da %.2f a %.2f Hz\n', ...
    median(w.fsGyr), min(w.fsGyr), max(w.fsGyr));
fprintf('Differenza tra giroscopio e accelerometro (stesso sensore): al massimo %.3f Hz\n', max(abs(w.fsGyr - w.fsAcc)));
fprintf('Scarto dalla sola retta dell''orologio: massimo %.0f us\n', max([w.scartoMaxGyr; w.scartoMaxAcc]));
fprintf('Deriva lenta tra i due orologi (corretta): mediana %.0f us, da %.0f a %.0f us; irregolarità veloce RMS: mediana %.2f us\n', ...
    median(w.derivaGyr), min(w.derivaGyr), max(w.derivaGyr), median(w.jitterGyr));
fprintf('Salto massimo tra pacchetti consecutivi: %.1f us (un pacchetto numerato male darebbe circa %.0f us)\n', ...
    max([w.saltoMaxGyr; w.saltoMaxAcc]), 2 * median(mezzoPacchetto));
fuori = w.saltoMaxGyr > mezzoPacchetto | w.saltoMaxAcc > mezzoPacchetto;
fprintf('Voli con un salto oltre mezzo pacchetto (possibile pacchetto numerato male): %d\n', nnz(fuori));
if any(fuori)
    disp(w(fuori, {'sessione', 'file', 'saltoMaxGyr', 'saltoMaxAcc'}));
end
fprintf('Campioni mancanti, intero log: giroscopio mediana %.2f%% (da %.2f%% a %.2f%%), accelerometro mediana %.2f%% (da %.2f%% a %.2f%%)\n', ...
    median(w.mancantiGyr), min(w.mancantiGyr), max(w.mancantiGyr), median(w.mancantiAcc), min(w.mancantiAcc), max(w.mancantiAcc));
fprintf('Campioni ricostruiti nei buchi corti: giroscopio mediana %.3f%%, accelerometro mediana %.2f%%\n', ...
    median(w.riempitiGyr), median(w.riempitiAcc));
fprintf('Istanti senza dato nell''hover: giroscopio mediana %.2f%% (max %.2f%%), accelerometro mediana %.2f%% (max %.2f%%), ESC max %.2f%%, comandi max %.2f%%\n', ...
    median(w.nanGyrHover), max(w.nanGyrHover), median(w.nanAccHover), max(w.nanAccHover), max(w.nanEscHover), max(w.nanCmdHover));
fprintf('Aggiornamenti della telemetria ESC: mediana %.1f Hz per motore; comandi registrati: mediana %.0f Hz\n', ...
    median(w.fsEsc), median(w.fsCmd));
fprintf('Controllo delle etichette dei motori: 6 motori su 6 coerenti in %d voli su %d\n', nnz(w.motoriCoerenti == 6), height(w));
if any(w.motoriCoerenti < 6)
    disp(w(w.motoriCoerenti < 6, {'sessione', 'file', 'motoriCoerenti'}));
end
fprintf('Energia tra %s, uniformato / grezzo: giroscopio da %.3f a %.3f dB, accelerometro da %.3f a %.3f dB\n', ...
    bandaTesto, min(w.controlloGyr), max(w.controlloGyr), min(w.controlloAcc), max(w.controlloAcc));
fprintf('Errore dovuto al riempimento dei buchi (accelerometro): mediana %.1f dB, peggiore %.1f dB\n', ...
    median(w.provaErroreAcc, 'omitnan'), max(w.provaErroreAcc));

if ~isempty(altri)
    fprintf('Altri voli (payload e traiettorie): %d. Salto massimo tra pacchetti %.1f us; motori coerenti 6 su 6 in %d voli; energia uniformato / grezzo da %.3f a %.3f dB; riempimento dei buchi, caso peggiore %.1f dB\n', ...
        height(altri), max([altri.saltoMaxGyr; altri.saltoMaxAcc]), nnz(altri.motoriCoerenti == 6), ...
        min([altri.controlloGyr; altri.controlloAcc]), max([altri.controlloGyr; altri.controlloAcc]), max(altri.provaErroreAcc));
end

% Confronto con analisi_dataset.m
diffFs = NaN;  diffHover = NaN;
fileAn = fullfile(cfg.root, 'results', 'analisi_dataset', '2_misure_per_volo.csv');
if isfile(fileAn)
    o = detectImportOptions(fileAn);
    o = setvartype(o, {'sessione', 'file'}, 'string');
    an = readtable(fileAn, o);
    [~, ia, ib] = intersect(w.sessione + "/" + w.file, an.sessione + "/" + an.file);
    diffFs = max(abs(w.fsGyr(ia) - an.fsPacchetti(ib)));
    diffHover = max(abs([w.inizioHover(ia) - an.inizioHover(ib); w.fineHover(ia) - an.fineHover(ib)]));
    fprintf('Confronto con analisi_dataset.m su %d voli: frequenza del sensore - frequenza dai pacchetti al massimo %.3f Hz; finestra di hover diversa al massimo di %.3f s\n', ...
        numel(ia), diffFs, diffHover);
else
    fprintf('Risultati di analisi_dataset.m non trovati: confronto saltato.\n');
end

% Dati mancanti nell'hover, volo per volo
etichette = w.sessione + " " + erase(w.file, ".ulg");
fig = nuovaFigura(1400, 480);
bar(1:height(w), [w.nanGyrHover w.nanAccHover w.nanEscHover]);
set(gca, 'XTick', 1:height(w), 'XTickLabel', cellstr(etichette), 'XTickLabelRotation', 60, 'TickLabelInterpreter', 'none');
legend({'giroscopio', 'accelerometro', 'ESC (almeno un motore)'}, 'Location', 'northwest');
ylabel('% di istanti senza dato'); grid on;
title('Dati mancanti nella finestra di hover dopo l''uniformazione');
salvaFigura(fig, cfg, '2_dati_mancanti_hover');

ind = {
    'voli',        'voli_uniformati',          height(w),                       'voli', 'voli di hover di base uniformati senza errori: gli indicatori sono su questi'
    'voli',        'altri_voli_uniformati',    height(altri),                   'voli', 'voli con payload e traiettorie uniformati senza errori'
    'voli',        'altri_voli_motori_coerenti', nnz(altri.motoriCoerenti == 6), 'voli', 'come voli_motori_coerenti, voli con payload e traiettorie'
    'orologio',    'fs_sensore_gyro_mediana',  median(w.fsGyr),                 'Hz',   'frequenza del giroscopio FIFO stimata con l''orologio del sensore, mediana sui voli'
    'orologio',    'fs_sensore_gyro_min',      min(w.fsGyr),                    'Hz',   'come sopra, minimo'
    'orologio',    'fs_sensore_gyro_max',      max(w.fsGyr),                    'Hz',   'come sopra, massimo'
    'orologio',    'diff_gyro_acc_max',        max(abs(w.fsGyr - w.fsAcc)),     'Hz',   'differenza massima tra frequenza stimata del giroscopio e dell''accelerometro'
    'orologio',    'scarto_max',               max([w.scartoMaxGyr; w.scartoMaxAcc]), 'us', 'scarto massimo dalla sola retta dell''orologio su tutti i voli'
    'orologio',    'deriva_gyro_mediana',      median(w.derivaGyr),             'us',   'parte lenta dello scarto, dal minimo al massimo, giroscopio, mediana sui voli'
    'orologio',    'deriva_gyro_max',          max(w.derivaGyr),                'us',   'come sopra, massimo'
    'orologio',    'jitter_gyro_mediana',      median(w.jitterGyr),             'us',   'parte veloce dello scarto (RMS), giroscopio, mediana sui voli'
    'orologio',    'jitter_acc_mediana',       median(w.jitterAcc),             'us',   'come sopra, accelerometro'
    'orologio',    'salto_max',                max([w.saltoMaxGyr; w.saltoMaxAcc]), 'us', 'salto più grande dello scarto tra pacchetti consecutivi su tutti i voli'
    'orologio',    'voli_salto_oltre_mezzo_pacchetto', nnz(fuori),              'voli', 'voli con un salto oltre mezzo pacchetto (pacchetto numerato male)'
    'mancanti',    'mancanti_gyro_mediana',    median(w.mancantiGyr),           '%',    'campioni del giroscopio mancanti nell''intero log, mediana'
    'mancanti',    'mancanti_gyro_max',        max(w.mancantiGyr),              '%',    'come sopra, massimo'
    'mancanti',    'mancanti_acc_mediana',     median(w.mancantiAcc),           '%',    'campioni dell''accelerometro mancanti nell''intero log, mediana'
    'mancanti',    'mancanti_acc_max',         max(w.mancantiAcc),              '%',    'come sopra, massimo'
    'mancanti',    'riempiti_acc_mediana',     median(w.riempitiAcc),           '%',    'campioni dell''accelerometro ricostruiti nei buchi corti, mediana'
    'mancanti',    'nan_gyro_hover_mediana',   median(w.nanGyrHover),           '%',    'istanti della griglia senza giroscopio nell''hover, mediana'
    'mancanti',    'nan_gyro_hover_max',       max(w.nanGyrHover),              '%',    'come sopra, massimo'
    'mancanti',    'nan_acc_hover_max',        max(w.nanAccHover),              '%',    'istanti della griglia senza accelerometro nell''hover, massimo'
    'mancanti',    'nan_esc_hover_max',        max(w.nanEscHover),              '%',    'istanti della griglia senza ESC (almeno un motore) nell''hover, massimo'
    'mancanti',    'nan_cmd_hover_max',        max(w.nanCmdHover),              '%',    'istanti della griglia senza comandi nell''hover, massimo'
    'frequenze',   'fs_esc_mediana',           median(w.fsEsc),                 'Hz',   'aggiornamenti al secondo della telemetria di ogni ESC, mediana'
    'frequenze',   'fs_cmd_mediana',           median(w.fsCmd),                 'Hz',   'campioni al secondo di actuator_motors, mediana'
    'filtro',      'ordine_filtro',            median(w.ordineFiltro),          '-',    'ordine del filtro anti-aliasing'
    'controlli',   'voli_motori_coerenti',     nnz(w.motoriCoerenti == 6),      'voli', 'voli in cui i comandi dei sei motori somigliano di più ai giri dello stesso motore'
    'controlli',   'controllo_gyro_min',       min(w.controlloGyr),             'dB',   ['energia tra ' bandaTesto ', uniformato / grezzo, giroscopio, minimo']
    'controlli',   'controllo_gyro_max',       max(w.controlloGyr),             'dB',   'come sopra, massimo'
    'controlli',   'controllo_acc_min',        min(w.controlloAcc),             'dB',   ['energia tra ' bandaTesto ', uniformato / grezzo, accelerometro, minimo']
    'controlli',   'controllo_acc_max',        max(w.controlloAcc),             'dB',   'come sopra, massimo'
    'controlli',   'prova_errore_acc_mediana', median(w.provaErroreAcc, 'omitnan'), 'dB', 'errore dovuto al riempimento dei buchi corti, accelerometro, mediana'
    'controlli',   'prova_errore_acc_max',     max(w.provaErroreAcc),           'dB',   'come sopra, caso peggiore'
    'confronto',   'diff_fs_analisi_dataset',  diffFs,                          'Hz',   'differenza massima tra frequenza stimata qui e frequenza dai pacchetti di analisi_dataset.m'
    'confronto',   'diff_hover_analisi_dataset', diffHover,                     's',    'differenza massima tra le finestre di hover di questo script e di analisi_dataset.m'
    };
ind = cell2table(ind, 'VariableNames', {'sezione', 'indicatore', 'valore', 'unita', 'descrizione'});
disp(ind(:, 1:4));
writetable(ind, fullfile(cfg.risultati, '2_indicatori.csv'));

%% 4. Due voli di esempio
% Figure per la presentazione e per controllare a occhio il risultato:
% orologio del sensore, spettri prima e dopo, segnali nel tempo, prova sul
% riempimento dei buchi. Il volo si rielabora da capo (circa 10-20 s).

fprintf('\n=== 4. Voli di esempio ===\n');
for e = 1:size(cfg.esempi, 1)
    i = find(hov.sessione == cfg.esempi(e, 1) & hov.file == cfg.esempi(e, 2), 1);
    if isempty(i) || ~ok(i)
        fprintf('%s/%s non disponibile tra i voli uniformati: salto.\n', cfg.esempi(e, 1), cfg.esempi(e, 2));
        continue
    end
    if hov.classe_pct(i) > 0
        descr = sprintf('%s/%s, pala di %s al %d%%', hov.sessione(i), hov.file(i), hov.motore_danneggiato(i), hov.classe_pct(i));
    else
        descr = sprintf('%s/%s, pale sane', hov.sessione(i), hov.file(i));
    end
    pref = sprintf('3_esempio%d_', e);
    fprintf('%s\n', descr);
    [dati, info, X] = uniformaVolo(fullfile(cfg.dati, hov.sessione(i), hov.file(i)), cfg);
    tg = seconds(dati.Time);
    w0 = info.inizioHover;  w1 = info.fineHover;

    % Orologio del sensore: scarti degli istanti dei pacchetti dalla retta
    fig = nuovaFigura(1000, 600);
    tl = tiledlayout(fig, 2, 1, 'TileSpacing', 'compact');
    title(tl, descr, 'Interpreter', 'none');
    nomiF = ["giroscopio" "accelerometro"];
    Fs = {X.orologioGyr, X.orologioAcc};
    stat = [info.derivaGyr info.jitterGyr info.saltoMaxGyr; info.derivaAcc info.jitterAcc info.saltoMaxAcc];
    for h = 1:2
        ax = nexttile(tl);
        plot(ax, Fs{h}.ts, Fs{h}.res * 1e6, '.', 'MarkerSize', 3, 'DisplayName', 'scarto di ogni pacchetto');
        hold(ax, 'on'); grid(ax, 'on');
        plot(ax, Fs{h}.ts, Fs{h}.lento * 1e6, '-', 'LineWidth', 1.5, 'DisplayName', 'parte lenta (deriva tra i due orologi)');
        xregion(ax, w0, w1, 'FaceAlpha', 0.1, 'HandleVisibility', 'off');
        ylabel(ax, 'scarto [\mus]');
        legend(ax, 'Location', 'north');
        title(ax, sprintf('%s: frequenza media stimata %.2f Hz', nomiF(h), Fs{h}.fs));
        subtitle(ax, sprintf('deriva lenta %.0f \\mus (corretta nei tempi), irregolarità veloce %.2f \\mus RMS, salto massimo tra pacchetti %.1f \\mus', stat(h, :)));
    end
    xlabel(ax, 'tempo [s]');
    salvaFigura(fig, cfg, [pref 'orologio']);

    % Spettri sullo stesso tratto di hover, prima e dopo l'uniformazione
    fig = nuovaFigura(1100, 520);
    tl = tiledlayout(fig, 1, 2, 'TileSpacing', 'compact');
    title(tl, descr, 'Interpreter', 'none');
    sp = {X.spettriGyr, X.spettriAcc};
    unitaPsd = ["(rad/s)^2/Hz" "(m/s^2)^2/Hz"];
    rapp = [info.controlloGyr info.controlloAcc];
    for h = 1:2
        ax = nexttile(tl);
        if isempty(sp{h}), continue; end
        semilogy(ax, sp{h}.fn, sp{h}.Pn, 'LineWidth', 0.8, 'DisplayName', sprintf('grezzo (%.0f Hz)', Fs{h}.fs));
        hold(ax, 'on'); grid(ax, 'on');
        semilogy(ax, sp{h}.fu, sp{h}.Pu, 'LineWidth', 1.2, 'DisplayName', sprintf('uniformato (%d Hz)', cfg.fs));
        xl = xline(ax, cfg.fPassa, '--');
        xl.DisplayName = sprintf('fine della banda passante (%d Hz)', cfg.fPassa);
        xl = xline(ax, cfg.fFerma, ':', 'LineWidth', 1.2);
        xl.DisplayName = sprintf('Nyquist della griglia (%d Hz)', cfg.fFerma);
        xlim(ax, [0 700]);
        xlabel(ax, 'frequenza [Hz]'); ylabel(ax, "PSD [" + unitaPsd(h) + "]");
        legend(ax, 'Location', 'southwest');
        title(ax, nomiF(h));
        subtitle(ax, sprintf('energia tra %s: uniformato / grezzo = %.3f dB', bandaTesto, rapp(h)));
    end
    salvaFigura(fig, cfg, [pref 'spettri']);

    % Segnali nel tempo, al centro dell'hover
    tc = (w0 + w1) / 2;
    fig = nuovaFigura(1100, 800);
    tl = tiledlayout(fig, 3, 1, 'TileSpacing', 'compact');
    title(tl, descr, 'Interpreter', 'none');
    ax = nexttile(tl);
    selN = X.gyr.tn >= tc & X.gyr.tn <= tc + 0.04;
    selG = tg >= tc & tg <= tc + 0.04;
    plot(ax, X.gyr.tn(selN) - tc, X.gyr.S(selN, 3), '.-', 'Color', [0.6 0.6 0.6], 'DisplayName', 'grezzo');
    hold(ax, 'on'); grid(ax, 'on');
    plot(ax, tg(selG) - tc, dati.gyr_z(selG), 'o-', 'LineWidth', 1.2, 'DisplayName', 'uniformato a 1 kHz');
    xlabel(ax, sprintf('tempo da %.1f s [s]', tc)); ylabel(ax, 'gyr\_z [rad/s]');
    legend(ax, 'Location', 'northeast');
    title(ax, 'Giroscopio: il segnale uniformato segue il grezzo senza le componenti sopra 400 Hz');
    ax = nexttile(tl); hold(ax, 'on'); grid(ax, 'on');
    selG = tg >= tc & tg <= tc + 3;
    colori = lines(6);
    for m = 1:6
        sel = X.esc(m).t >= tc & X.esc(m).t <= tc + 3;
        plot(ax, X.esc(m).t(sel) - tc, X.esc(m).rpm(sel), '.', 'Color', colori(m, :), 'MarkerSize', 10, 'HandleVisibility', 'off');
        plot(ax, tg(selG) - tc, dati.("rpm_M" + m)(selG), '-', 'Color', colori(m, :), 'DisplayName', "M" + m);
    end
    xlabel(ax, sprintf('tempo da %.1f s [s]', tc)); ylabel(ax, 'giri [RPM]');
    legend(ax, 'Location', 'eastoutside');
    title(ax, 'Giri dagli ESC: aggiornamenti registrati (punti) e valori sulla griglia (linee)');
    ax = nexttile(tl); hold(ax, 'on'); grid(ax, 'on');
    sel = X.tCmd >= tc & X.tCmd <= tc + 0.1;
    selG = tg >= tc & tg <= tc + 0.1;
    plot(ax, X.tCmd(sel) - tc, X.cmd(sel, 1), '.', 'MarkerSize', 12, 'DisplayName', 'campioni registrati');
    plot(ax, tg(selG) - tc, dati.cmd_M1(selG), '-', 'LineWidth', 1.2, 'DisplayName', 'griglia a 1 kHz');
    xlabel(ax, sprintf('tempo da %.1f s [s]', tc)); ylabel(ax, 'comando a M1 [-]');
    legend(ax, 'Location', 'eastoutside');
    title(ax, 'Comando a M1 (actuator\_motors): campioni registrati e valori sulla griglia');
    subtitle(ax, sprintf('controllo delle etichette: comando coerente con i giri dello stesso motore in %d motori su 6', ...
        info.motoriCoerenti));
    salvaFigura(fig, cfg, [pref 'segnali']);

    % Prova sul riempimento dei buchi dell'accelerometro
    if ~isempty(X.prova)
        fig = nuovaFigura(900, 480);
        semilogy(X.prova.f, X.prova.Ps, 'LineWidth', 1, 'DisplayName', 'accelerometro uniformato');
        hold on; grid on;
        semilogy(X.prova.f, X.prova.Pe, 'LineWidth', 1, 'DisplayName', 'differenza dovuta ai buchi aggiunti');
        xregion(cfg.bandaControllo(1), cfg.bandaControllo(2), 'FaceAlpha', 0.08, 'HandleVisibility', 'off');
        xlim([0 500]);
        xlabel('frequenza [Hz]'); ylabel('PSD [(m/s^2)^2/Hz]');
        legend('Location', 'northeast');
        title(descr, 'Interpreter', 'none');
        subtitle(sprintf('accelerometro: errore del riempimento dei buchi tra %s = %.1f dB', bandaTesto, info.provaErroreAcc));
        salvaFigura(fig, cfg, [pref 'prova_buchi']);
    end
end
fprintf('\nRisultati in %s\n', cfg.risultati);

%% Funzioni locali

function s = infoVuota()
% Struttura dei risultati di un volo, con tutti i campi a valore mancante
s = struct('errore', "", 'tInizio', NaN, 'tFine', NaN, 'durata', NaN, 'campioni', NaN, ...
    'fsGyr', NaN, 'fsAcc', NaN, 'scartoMaxGyr', NaN, 'derivaGyr', NaN, 'jitterGyr', NaN, 'saltoMaxGyr', NaN, ...
    'scartoMaxAcc', NaN, 'derivaAcc', NaN, 'jitterAcc', NaN, 'saltoMaxAcc', NaN, ...
    'mancantiGyr', NaN, 'mancantiAcc', NaN, 'riempitiGyr', NaN, 'riempitiAcc', NaN, 'ordineFiltro', NaN, ...
    'nanGyr', NaN, 'nanAcc', NaN, 'nanEsc', NaN, 'nanCmd', NaN, 'inizioHover', NaN, 'fineHover', NaN, ...
    'nanGyrHover', NaN, 'nanAccHover', NaN, 'nanEscHover', NaN, 'nanCmdHover', NaN, 'riempitiAccHover', NaN, ...
    'fsEsc', NaN, 'fsCmd', NaN, 'motoriCoerenti', NaN, 'controlloGyr', NaN, 'controlloAcc', NaN, ...
    'provaErroreAcc', NaN, 'parametri', []);
end

function [dati, info, X] = uniformaVolo(f, cfg)
% Uniformazione di un volo (vedi sezione 2). X contiene i dati intermedi per
% le figure dei voli di esempio.
info = infoVuota();
u = ulogreader(f);
msg = readTopicMsgs(u, 'TopicNames', {'sensor_gyro_fifo', 'sensor_accel_fifo', 'esc_status', 'actuator_motors'});
gyr = prendi(msg, "sensor_gyro_fifo");
acc = prendi(msg, "sensor_accel_fifo");
esc = prendi(msg, "esc_status");
act = prendi(msg, "actuator_motors");
if isempty(gyr) || isempty(acc) || isempty(esc) || isempty(act)
    error('Nel log manca uno dei topic richiesti.');
end

% Segnali come registrati
Fg = leggiFifo(gyr);
Fa = leggiFifo(acc);
E = leggiEsc(esc);
[tCmd, iu] = unique(tempoSample(act));
cmd = double(act.control(iu, 1:6));      % control(1:6) = motori M1-M6 (documentazione PX4)

% Finestra di hover, con la stessa regola e gli stessi dati di analisi_dataset.m
[rpmGrezzi, ~] = leggiRpm(esc);
[w0, w1] = finestraHover(seconds(esc.Properties.RowTimes), rpmGrezzi, cfg);

% Griglia comune: istanti multipli di 1/fs nell'intervallo coperto da tutti i segnali
tIni = max([Fg.tn(1), Fa.tn(1), max(arrayfun(@(e) e.t(1), E)), tCmd(1)]);
tFin = min([Fg.tn(end), Fa.tn(end), min(arrayfun(@(e) e.t(end), E)), tCmd(end)]);
tg = (ceil(tIni * cfg.fs):floor(tFin * cfg.fs))' / cfg.fs;

% FIFO: riempimento dei buchi corti, filtro anti-aliasing, interpolazione sulla griglia
dG = progettaFiltro(Fg.fs, cfg);
dA = progettaFiltro(Fa.fs, cfg);
[Yg, riempG, sg] = uniformaFifo(Fg, tg, dG, cfg, []);
[Ya, riempA, sa] = uniformaFifo(Fa, tg, dA, cfg, []);

% ESC: un'interpolazione per motore, sui suoi istanti di aggiornamento
n = numel(tg);
R = NaN(n, 6);  I = NaN(n, 6);  V = NaN(n, 6);
fsEsc = NaN(1, 6);
for m = 1:6
    soglia = cfg.sogliaBuco * median(diff(E(m).t));
    Y = interpolaConBuchi(E(m).t, [E(m).rpm E(m).corrente E(m).tensione], tg, soglia);
    R(:, m) = Y(:, 1);
    I(:, m) = Y(:, 2);
    V(:, m) = Y(:, 3);
    fsEsc(m) = (numel(E(m).t) - 1) / (E(m).t(end) - E(m).t(1));
end
tensione = mean(V, 2, 'omitnan');

% Comandi ai motori
C = interpolaConBuchi(tCmd, cmd, tg, cfg.sogliaBuco * median(diff(tCmd)));

% Timetable del volo
nomi = ["gyr_x" "gyr_y" "gyr_z" "acc_x" "acc_y" "acc_z" "rpm_M" + (1:6) "corrente_M" + (1:6) ...
        "tensione_esc" "cmd_M" + (1:6)];
unita = ["rad/s" "rad/s" "rad/s" "m/s^2" "m/s^2" "m/s^2" repmat("RPM", 1, 6) repmat("A", 1, 6) "V" repmat("-", 1, 6)];
dati = array2timetable([Yg Ya R I tensione C], 'RowTimes', seconds(tg), 'VariableNames', cellstr(nomi));
dati.gyr_riempito = riempG;
dati.acc_riempito = riempA;
dati.Properties.VariableUnits = cellstr([unita "-" "-"]);

% Riepilogo del volo
inH = tg >= w0 & tg <= w1;
info.tInizio = tg(1);   info.tFine = tg(end);
info.durata = tg(end) - tg(1);   info.campioni = n;
info.fsGyr = Fg.fs;   info.fsAcc = Fa.fs;
info.scartoMaxGyr = max(abs(Fg.res)) * 1e6;
info.derivaGyr = (max(Fg.lento) - min(Fg.lento)) * 1e6;
info.jitterGyr = sqrt(mean((Fg.res - Fg.lento) .^ 2)) * 1e6;
info.saltoMaxGyr = Fg.saltoMax * 1e6;
info.scartoMaxAcc = max(abs(Fa.res)) * 1e6;
info.derivaAcc = (max(Fa.lento) - min(Fa.lento)) * 1e6;
info.jitterAcc = sqrt(mean((Fa.res - Fa.lento) .^ 2)) * 1e6;
info.saltoMaxAcc = Fa.saltoMax * 1e6;
info.mancantiGyr = 100 * Fg.persi / Fg.K;   info.mancantiAcc = 100 * Fa.persi / Fa.K;
info.riempitiGyr = 100 * sg.riempiti / Fg.K;   info.riempitiAcc = 100 * sa.riempiti / Fa.K;
info.ordineFiltro = filtord(dG);
info.nanGyr = 100 * mean(isnan(Yg(:, 1)));
info.nanAcc = 100 * mean(isnan(Ya(:, 1)));
info.nanEsc = 100 * mean(any(isnan(R), 2));
info.nanCmd = 100 * mean(any(isnan(C), 2));
info.inizioHover = w0;   info.fineHover = w1;
info.nanGyrHover = 100 * mean(isnan(Yg(inH, 1)));
info.nanAccHover = 100 * mean(isnan(Ya(inH, 1)));
info.nanEscHover = 100 * mean(any(isnan(R(inH, :)), 2));
info.nanCmdHover = 100 * mean(any(isnan(C(inH, :)), 2));
info.riempitiAccHover = 100 * mean(riempA(inH));
info.fsEsc = median(fsEsc);
info.fsCmd = (numel(tCmd) - 1) / (tCmd(end) - tCmd(1));

% Controlli
info.motoriCoerenti = coerenzaMotori(C(inH, :), R(inH, :));
[info.controlloGyr, spG] = confrontaSpettri(sg, Fg, Yg, tg, inH, cfg);
[info.controlloAcc, spA] = confrontaSpettri(sa, Fa, Ya, tg, inH, cfg);
[info.provaErroreAcc, prova] = provaRiempimento(Fa, sa, Ya, tg, dA, inH, cfg);

if nargout > 2
    X.orologioGyr = struct('ts', Fg.ts, 'res', Fg.res, 'lento', Fg.lento, 'fs', Fg.fs);
    X.orologioAcc = struct('ts', Fa.ts, 'res', Fa.res, 'lento', Fa.lento, 'fs', Fa.fs);
    X.gyr = struct('tn', sg.tn, 'S', sg.S);
    X.esc = E;
    X.tCmd = tCmd;
    X.cmd = cmd;
    X.spettriGyr = spG;
    X.spettriAcc = spA;
    X.prova = prova;
end
end

function F = leggiFifo(tt)
% Campioni di un topic FIFO messi su un indice uniforme (NaN dove mancano) e
% orologio del sensore stimato dagli istanti dei pacchetti.
ns = double(tt.samples);
nTip = mode(ns);
if any(ns ~= nTip)
    error('Pacchetti FIFO con numero di campioni variabile (da %d a %d): caso non previsto.', min(ns), max(ns));
end
ts = tempoSample(tt);             % istante di ogni pacchetto [s]
P = numel(ts);

% Numero di ogni pacchetto, contando anche quelli persi. Tra due pacchetti
% consecutivi passa l'intervallo tipico; un intervallo oltre 1,5 volte il
% mediano è un buco, e i pacchetti persi sono quanti intervalli tipici ci
% stanno meno uno. L'intervallo tipico è la media degli intervalli normali:
% somma di intervalli consecutivi, quindi l'irregolarità dei singoli tempi si
% compensa.
dts = diff(ts);
normali = dts < 1.5 * median(dts);
intervallo = mean(dts(normali));
salto = ones(P - 1, 1);
salto(~normali) = max(round(dts(~normali) / intervallo), 1);
p = [0; cumsum(salto)];

% Orologio del sensore. Il sensore campiona a frequenza costante, quindi
% l'istante di un pacchetto cresce in modo lineare con il numero dell'ultimo
% campione che contiene: ts = a + b * n. La retta dei minimi quadrati dà il
% periodo di campionamento medio b e l'istante a del campione 0. Un eventuale
% ritardo costante tra campionamento e registrazione finisce in a e sposta
% tutti i campioni dello stesso tempo, senza cambiare le frequenze.
% Gli scarti dalla retta hanno due parti: una lenta, perché l'orologio del
% sensore e quello del controllore non mantengono lo stesso rapporto per tutto
% il volo (deriva), e una veloce, l'irregolarità con cui vengono registrati gli
% istanti dei pacchetti. La parte lenta è la mediana mobile su 1001 pacchetti
% (circa 1 s) e si aggiunge alla retta negli istanti dei campioni: così i FIFO
% restano allineati a ESC e comandi anche quando la deriva arriva al ms.
% Un pacchetto numerato male comparirebbe invece come un salto di circa 1 ms
% tra due pacchetti consecutivi.
n = nTip * p + (nTip - 1);
nm = mean(n);
tm = mean(ts);
b = sum((n - nm) .* (ts - tm)) / sum((n - nm) .^ 2);
a = tm - b * nm;

% Sequenza uniforme: ogni campione al suo indice, NaN dove manca
K = nTip * (p(end) + 1);
S = NaN(K, 3);
idx = nTip * p' + (0:nTip - 1)' + 1;      % nTip x P: indici dei campioni di ogni pacchetto
sc = double(tt.scale);                     % scala del pacchetto: valore intero -> unità fisiche
assi = {'x', 'y', 'z'};
for k = 1:3
    M = (double(tt.(assi{k})(:, 1:nTip)) .* sc).';
    S(idx(:), k) = M(:);
end

F.res = ts - (a + b * n);                  % scarto di ogni pacchetto dalla retta [s]
F.lento = movmedian(F.res, 1001);          % parte lenta: deriva tra i due orologi [s]
F.saltoMax = max(abs(diff(F.res)));        % salto più grande tra pacchetti consecutivi [s]
k0 = (0:K - 1)';
F.tn = a + b * k0 + interp1(n, F.lento, k0, 'linear', 'extrap');   % istanti dei campioni, orologio del controllore [s]
F.S = S;   F.a = a;   F.b = b;   F.fs = 1 / b;   F.K = K;   F.nTip = nTip;
F.ts = ts;   F.persi = K - nTip * P;
end

function d = progettaFiltro(fs, cfg)
% Passa basso FIR (risposta all'impulso finita) a fase lineare, progettato con
% il metodo equiripple: ondulazione al massimo cfg.ripple dB fino a cfg.fPassa,
% attenuazione di almeno cfg.attenuazione dB sopra cfg.fFerma.
d = designfilt('lowpassfir', 'PassbandFrequency', cfg.fPassa, 'StopbandFrequency', cfg.fFerma, ...
    'PassbandRipple', cfg.ripple, 'StopbandAttenuation', cfg.attenuazione, ...
    'DesignMethod', 'equiripple', 'SampleRate', fs);
end

function [Y, riempGriglia, s] = uniformaFifo(F, tg, d, cfg, tBuchi)
% Dal segnale FIFO alla griglia comune. tBuchi (istanti, s) aggiunge buchi
% artificiali: serve solo alla prova sul riempimento; normalmente è vuoto.
S = F.S;
if ~isempty(tBuchi)
    kk = round(interp1(F.tn, (1:F.K)', tBuchi));     % NaN fuori dal segnale
    S(kk(~isnan(kk)), :) = NaN;
end

% Buchi: tratti di campioni mancanti consecutivi. Quelli corti si riempiono,
% con un'interpolazione cubica a tratti (pchip) che passa per i campioni noti
% e non oscilla oltre i valori vicini; quelli lunghi e quelli ai bordi restano NaN.
manca = isnan(S(:, 1));
dm = diff([0; manca; 0]);
ini = find(dm == 1);
fin = find(dm == -1) - 1;
corti = (fin - ini + 1) <= cfg.maxRiempiti * F.nTip & ini > 1 & fin < F.K;
riempito = false(F.K, 1);
for r = find(corti)'
    riempito(ini(r):fin(r)) = true;
end
noti = find(~manca);
S(riempito, :) = interp1(noti, S(noti, :), find(riempito), cfg.riempimento);
valido = ~manca | riempito;

% Filtro e interpolazione, un tratto continuo alla volta. filtfilt applica il
% filtro in avanti e all'indietro: lo sfasamento si annulla (nessun ritardo) e
% l'attenuazione in dB raddoppia. Ai bordi di un tratto il filtro non ha dati
% veri da entrambi i lati: si scarta mezzo filtro per parte.
tn = F.tn;                                 % istanti dei campioni sull'orologio del controllore
Y = NaN(numel(tg), 3);
ordine = filtord(d);
mezzo = ceil(ordine / 2);
dv = diff([0; valido; 0]);
iniT = find(dv == 1);
finT = find(dv == -1) - 1;
for r = 1:numel(iniT)
    i0 = iniT(r);
    i1 = finT(r);
    if i1 - i0 + 1 <= 3 * ordine + 2 * mezzo
        continue                            % tratto troppo corto per il filtro
    end
    x = filtfilt(d, S(i0:i1, :));
    k = (i0 + mezzo):(i1 - mezzo);
    sel = tg >= tn(k(1)) & tg <= tn(k(end));
    Y(sel, :) = interp1(tn(k), x(k - i0 + 1, :), tg(sel), 'spline');
end

% Istanti della griglia vicini a un campione riempito
riempGriglia = interp1(tn, double(riempito), tg, 'linear', 0) > 0;
s.riempiti = nnz(riempito);
s.tRiempiti = tn(riempito);
s.S = S;
s.tn = tn;
end

function E = leggiEsc(esc)
% Telemetria degli ESC, motore per motore. Ogni ESC ha un proprio istante di
% aggiornamento (esc[k].timestamp, sfasati di qualche ms tra un ESC e l'altro):
% si usano quelli, tenendo una sola volta ogni aggiornamento. Il motore si
% ricava da actuator_function (101 = M1 ... 106 = M6).
nomi = string(esc.Properties.VariableNames);
indici = regexp(nomi, '\d+', 'match', 'once');
tRiga = seconds(esc.Properties.RowTimes);
E = repmat(struct('t', [], 'rpm', [], 'corrente', [], 'tensione', []), 1, 6);
trovati = false(1, 6);
for nr = nomi(contains(nomi, "esc_rpm"))
    k = regexp(nr, '\d+', 'match', 'once');
    stesso = indici == k;
    nomeFun = nomi(contains(nomi, "actuator_function") & stesso);
    nomeT   = nomi(endsWith(nomi, "timestamp") & stesso);
    nomeI   = nomi(contains(nomi, "esc_current") & stesso);
    nomeV   = nomi(contains(nomi, "esc_voltage") & stesso);
    if isempty(nomeFun) || isempty(nomeT) || isempty(nomeI) || isempty(nomeV), continue; end
    fun = double(esc.(nomeFun(1)));
    fun = fun(fun > 0);
    if isempty(fun), continue; end
    m = mode(fun) - 100;
    if m < 1 || m > 6, continue; end
    t = inSecondi(esc.(nomeT(1)));
    valido = t > 0;
    scarto = median(tRiga(valido) - t(valido));
    if abs(scarto) > 0.5                   % stessa base dei tempi di riga (come in tempoSample)
        t = t + scarto;
    end
    x = [double(esc.(nr)) double(esc.(nomeI(1))) double(esc.(nomeV(1)))];
    [tu, iu] = unique(t(valido));         % un valore per aggiornamento, in ordine di tempo
    x = x(valido, :);
    E(m).t = tu;
    E(m).rpm = x(iu, 1);
    E(m).corrente = x(iu, 2);
    E(m).tensione = x(iu, 3);
    trovati(m) = true;
end
if ~all(trovati)
    error('Telemetria ESC non trovata per: %s.', strjoin(compose('M%d', find(~trovati)), ', '));
end
end

function Y = interpolaConBuchi(t, X, tg, soglia)
% Interpolazione lineare sulla griglia; NaN fuori dai dati e dove i due
% campioni che racchiudono l'istante distano più di 'soglia' secondi (dati persi).
Y = interp1(t, X, tg, 'linear');
j = interp1(t, (1:numel(t))', tg, 'previous');      % campione precedente
interno = ~isnan(j) & j < numel(t);
buco = false(size(tg));
buco(interno) = t(j(interno) + 1) - t(j(interno)) > soglia;
Y(buco, :) = NaN;
end

function n = coerenzaMotori(C, R)
% Controllo delle etichette dei motori. A ogni istante si toglie la media dei
% sei motori (la spinta comune, che fa salire e scendere tutti i giri insieme);
% la parte che resta distingue un motore dagli altri, e il comando di un motore
% deve somigliare di più ai giri dello stesso motore. n = motori per cui la
% correlazione più alta è con il proprio motore.
n = NaN;
ok = all(isfinite(C), 2) & all(isfinite(R), 2);
if nnz(ok) < 100, return; end
C = C(ok, :) - mean(C(ok, :), 2);
R = R(ok, :) - mean(R(ok, :), 2);
[~, j] = max(corr(C, R), [], 2);
n = nnz(j' == 1:6);
end

function [rapporto, sp] = confrontaSpettri(s, F, Y, tg, inH, cfg)
% Spettro del segnale grezzo e di quello uniformato sullo stesso tratto
% continuo dell'hover; rapporto delle energie nella banda dei rotori (dB).
rapporto = NaN;
sp = [];
[ia, ib] = trattoContinuo(~isnan(Y(:, 1)) & inH);
if isempty(ia) || ib - ia < 2 * cfg.fs, return; end      % servono almeno 2 s
k = round(interp1(F.tn, (1:F.K)', tg([ia ib])));       % campioni grezzi dello stesso tratto
xs = s.S(k(1):k(2), :);
if any(isnan(xs(:))), return; end
% Segmenti di Welch della stessa durata (2048 campioni a 1 kHz, 2,048 s), così
% che i due spettri medino lo stesso tratto di segnale con gli stessi pesi
[Pn, fn] = psdTotale(xs, F.fs, round(2^11 * F.fs / cfg.fs));
[Pu, fu] = psdTotale(Y(ia:ib, :), cfg.fs, 2^11);
rapporto = 10 * log10(energiaBanda(Pu, fu, cfg.bandaControllo) / energiaBanda(Pn, fn, cfg.bandaControllo));
sp = struct('fn', fn, 'Pn', Pn, 'fu', fu, 'Pu', Pu);
end

function [errore, pr] = provaRiempimento(F, s, Y, tg, d, inH, cfg)
% Stima dell'errore dovuto al riempimento dei buchi corti. L'errore vero non
% si può misurare, perché nei buchi il segnale non c'è. Si aggiungono allora
% buchi con la stessa distribuzione di quelli veri (gli stessi, spostati di
% cfg.spostamentoProva), si ripete l'uniformazione e si misura quanto il
% risultato cambia nella banda dei rotori, rispetto all'energia del segnale.
errore = NaN;
pr = [];
if s.riempiti == 0, return; end
Yt = uniformaFifo(F, tg, d, cfg, s.tRiempiti + cfg.spostamentoProva);
[ia, ib] = trattoContinuo(~isnan(Y(:, 1)) & ~isnan(Yt(:, 1)) & inH);
if isempty(ia) || ib - ia < 2 * cfg.fs, return; end
[Ps, f] = psdTotale(Y(ia:ib, :), cfg.fs, 2^11);
Pe = psdTotale(Yt(ia:ib, :) - Y(ia:ib, :), cfg.fs, 2^11);
errore = 10 * log10(energiaBanda(Pe, f, cfg.bandaControllo) / energiaBanda(Ps, f, cfg.bandaControllo));
pr = struct('f', f, 'Ps', Ps, 'Pe', Pe);
end

function [ia, ib] = trattoContinuo(m)
% Primo e ultimo indice del tratto più lungo in cui la maschera m è vera
ia = [];
ib = [];
dm = diff([0; m(:); 0]);
ini = find(dm == 1);
fin = find(dm == -1) - 1;
if isempty(ini), return; end
[~, j] = max(fin - ini);
ia = ini(j);
ib = fin(j);
end

function [w0, w1] = finestraHover(t, rpm, cfg)
% Hover stabile, come in analisi_dataset.m: il tratto continuo più lungo in cui
% il giro medio dei motori supera cfg.sogliaVolo volte il suo 95-esimo
% percentile, senza cfg.margine secondi a ciascun estremo e al massimo
% cfg.durataMax secondi al centro.
m = mean(rpm, 2);
inVolo = m > cfg.sogliaVolo * prctile(m, 95);
d = diff([0; double(inVolo(:)); 0]);
inizi = find(d == 1);
fini = find(d == -1) - 1;
[~, j] = max(fini - inizi);
a = t(inizi(j)) + cfg.margine;
b = t(fini(j)) - cfg.margine;
if b <= a
    error('Tratto di hover troppo breve.');
end
c = (a + b) / 2;
h = min(b - a, cfg.durataMax) / 2;
w0 = c - h;
w1 = c + h;
end

function [rpm, motori] = leggiRpm(esc)
% Giri per motore da esc_status, come in analisi_dataset.m (serve alla finestra di hover)
nomi = string(esc.Properties.VariableNames);
indici = regexp(nomi, '\d+', 'match', 'once');
rpm = [];
motori = [];
for nr = nomi(contains(nomi, "esc_rpm"))
    k = regexp(nr, '\d+', 'match', 'once');
    nomeFun = nomi(contains(nomi, "actuator_function") & indici == k);
    if isempty(nomeFun), continue; end
    fun = double(esc.(nomeFun(1)));
    fun = fun(fun > 0);
    if isempty(fun), continue; end
    m = mode(fun) - 100;
    if m < 1 || m > 6, continue; end
    rpm = [rpm, double(esc.(nr))]; %#ok<AGROW>
    motori = [motori, m]; %#ok<AGROW>
end
if isempty(motori)
    error('Colonne esc_rpm / actuator_function non trovate in esc_status.');
end
[motori, ordine] = sort(motori);
rpm = rpm(:, ordine);
end

function [P, f] = psdTotale(X, fs, n)
% PSD di Welch (finestra di Hann, sovrapposizione di mezzo segmento), sommata
% sui tre assi. La sovrapposizione deve essere un numero intero di campioni:
% floor serve quando n è dispari (segmenti dei FIFO della stessa durata di
% quelli a 1 kHz, vedi confrontaSpettri).
X = X - mean(X, 1);
n = min(n, 2^floor(log2(size(X, 1))));
[P, f] = pwelch(X, hann(n), floor(n / 2), n, fs);
P = sum(P, 2);
end

function E = energiaBanda(P, f, banda)
% Integrale della PSD nella banda, cioè la potenza del segnale in quella banda
sel = f >= banda(1) & f <= banda(2);
E = trapz(f(sel), P(sel));
end

function tt = prendi(dati, nome)
% Timetable dell'istanza 0 di un topic (vuota se il topic manca)
idx = find(string(dati.TopicNames) == nome & dati.InstanceID == 0, 1);
if isempty(idx)
    tt = timetable.empty;
else
    tt = dati.TopicMessages{idx};
end
end

function t = tempoSample(tt)
% timestamp_sample in secondi, sulla stessa base dei tempi di riga
t = inSecondi(tt.timestamp_sample);
scarto = median(seconds(tt.Properties.RowTimes) - t);
if abs(scarto) > 0.5
    t = t + scarto;
end
end

function x = inSecondi(x)
% Campo di tempo in secondi: ulogreader restituisce durate (duration); in
% alternativa il campo è un intero in microsecondi
if isduration(x)
    x = seconds(x);
else
    x = double(x) * 1e-6;
end
end

function fig = nuovaFigura(larghezza, altezza)
fig = figure('Position', [100 100 larghezza altezza]);
try
    fig.Theme = 'light';    % figure chiare, leggibili in presentazione e in relazione
catch
end
end

function salvaFigura(fig, cfg, nome)
exportgraphics(fig, fullfile(cfg.risultati, string(nome) + ".png"), 'Resolution', 150);
end
