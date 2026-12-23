%% analisi_dataset.m
% Analisi preliminare del dataset (revisione del 22/12/2026).
%
% Lo script raccoglie le verifiche fatte sul dataset e le scelte che ne derivano:
%   1. composizione del dataset e fattori di confondimento;
%   2. misure su ogni volo di hover (base dei tempi, IMU registrata, giri dei
%      motori, vibrazioni alla prima e alla seconda armonica);
%   3. base dei tempi dei dati inerziali grezzi e IMU da cui provengono;
%   4. due voli di esempio: intervalli tra pacchetti, spettri, scala dell'accelerometro;
%   5. frequenza delle vibrazioni, giri dei motori e seconda armonica;
%   6. frequenze di registrazione nelle diverse sessioni;
%   7. indicatori di sintesi.
%
% Uso: dalla cartella del progetto (uav-propeller-fault-detection),
%      run('src/analisi_dataset.m').
% Ingressi: raw_data/registro_voli.csv e raw_data/<sessione>/<volo>.ulg.
% Uscite:   results/analisi_dataset/: tabelle CSV numerate per sezione, figure PNG
%           e 0_dizionario_colonne.csv, che descrive le colonne delle tabelle.
% La sezione 2 salva le misure di ogni volo in cache/analisi_dataset.mat, fuori
% da results e non versionata. Le esecuzioni successive ripartono da lì finché
% non cambiano i voli, i parametri delle misure o cfg.versioneMisure; per
% rileggere comunque tutti i log: cfg.ricalcola = true.

%% 0. Impostazioni
clear; clc; close all;

percorso = mfilename('fullpath');
if isempty(percorso)
    cfg.root = pwd;                       % esecuzione per sezioni: cartella corrente = cartella del progetto
else
    cfg.root = fileparts(fileparts(percorso));
end
cfg.dati       = fullfile(cfg.root, 'raw_data');
cfg.risultati  = fullfile(cfg.root, 'results', 'analisi_dataset');
cfg.cache      = fullfile(cfg.root, 'cache');
cfg.uso        = "nucleo_hover";          % voli su cui si sviluppa il metodo
cfg.esempi     = ["2026-05-27" "13_56_40.ulg";     % pale sane
                  "2026-05-27" "16_07_29.ulg"];    % pala di M1 danneggiata al 10%
cfg.sogliaVolo = 0.7;       % hover: giro medio dei motori sopra il 70% del 95-esimo percentile
cfg.margine    = 5;         % s scartati dopo il decollo e prima dell'atterraggio
cfg.durataMax  = 60;        % s analizzati al massimo per volo, al centro dell'hover
cfg.nPSD       = 2^14;      % campioni per segmento della PSD dei FIFO (circa 2 s, risoluzione 0.5 Hz)
cfg.bandaPicco = [60 160];  % Hz, banda in cui cercare la vibrazione dei rotori (1x)
cfg.semiBanda  = 0.10;      % semibanda relativa attorno a 1x e 2x per l'energia delle armoniche
cfg.bandaLarga = [60 350];  % Hz, banda in cui si guarda se il picco più alto è alla 1x o alla 2x
cfg.versioneMisure = 3;     % da aumentare quando cambia analizzaVolo: la cache vecchia non vale più
cfg.ricalcola  = false;

if ~isfolder(cfg.risultati), mkdir(cfg.risultati); end
if ~isfolder(cfg.cache), mkdir(cfg.cache); end

%% 1. Composizione del dataset e fattori di confondimento
% Il registro dei voli è trascritto dai README delle sessioni. La colonna
% uso_proposto separa i voli di hover stazionario (nucleo_hover), su cui si
% sviluppa il metodo, dai voli con payload, dalle traiettorie e dai voli da
% scartare. Un fattore di confondimento è una variabile diversa dal guasto che
% cambia insieme alla classe (sessione, vento, tipo di volo): il classificatore
% potrebbe imparare quella al posto del guasto (slide 15, pp. 51-52).

fileReg = fullfile(cfg.dati, 'registro_voli.csv');
opts = detectImportOptions(fileReg, 'Delimiter', ',');
testo = ["sessione" "file" "tipo_volo" "motore_danneggiato" "payload" "vento_kmh" "uso_proposto" "nota"];
opts = setvartype(opts, testo, 'string');
opts = setvartype(opts, ["classe_pct" "durata_s"], 'double');
reg = readtable(fileReg, opts);
for v = testo
    reg.(v)(ismissing(reg.(v))) = "";
end

fprintf('\n=== 1. Composizione del dataset ===\n');
fprintf('Voli nel registro: %d\n', height(reg));
disp(groupcounts(reg, 'uso_proposto'));

hov = reg(reg.uso_proposto == cfg.uso, :);
hov.danneggiato = hov.classe_pct > 0;
hov.motore = str2double(erase(hov.motore_danneggiato, "M"));    % NaN per i voli sani

sessioni = unique(hov.sessione);
nS = numel(sessioni);
conf = table(sessioni, zeros(nS, 1), zeros(nS, 1), zeros(nS, 1), strings(nS, 1), ...
    'VariableNames', {'sessione', 'sani', 'pala_5', 'pala_10', 'vento_kmh'});
copertura = zeros(nS, 6);
for k = 1:nS
    r = hov.sessione == sessioni(k);
    conf.sani(k)      = nnz(r & hov.classe_pct == 0);
    conf.pala_5(k)    = nnz(r & hov.classe_pct == 5);
    conf.pala_10(k)   = nnz(r & hov.classe_pct == 10);
    conf.vento_kmh(k) = strjoin(unique(hov.vento_kmh(r))', ", ");
    for m = 1:6
        copertura(k, m) = nnz(r & hov.motore == m);
    end
end
fprintf('\nVoli di hover per sessione e classe:\n');
disp(conf);
copertura = array2table(copertura, 'RowNames', cellstr(sessioni), 'VariableNames', compose('M%d', 1:6));
fprintf('Voli danneggiati per sessione e motore:\n');
disp(copertura);
writetable(conf, fullfile(cfg.risultati, '1_voli_per_sessione.csv'));
writetable(copertura, fullfile(cfg.risultati, '1_motori_danneggiati.csv'), 'WriteRowNames', true);

fig = nuovaFigura(700, 420);
bar(categorical(conf.sessione), [conf.sani conf.pala_5 conf.pala_10], 'stacked');
legend({'pale sane', 'pala al 5%', 'pala al 10%'}, 'Location', 'northwest');
ylabel('numero di voli'); grid on;
title('Voli di hover per sessione e classe');
salvaFigura(fig, cfg, '1_voli_per_sessione');

%% 2. Misure su ogni volo di hover
% Per ogni volo si individua il tratto di hover stabile dai giri dei motori e
% si misurano: base dei tempi dei FIFO, IMU da cui provengono, scala
% dell'accelerometro, giri dei motori, frequenza dominante delle vibrazioni (sul
% giroscopio grezzo e sulla velocità angolare elaborata da PX4), frequenze di
% registrazione dei topic principali e parametri di logging e filtri. I dettagli
% sono nelle funzioni locali in fondo al file. Le misure si salvano in cache;
% l'energia alla prima e alla seconda armonica si calcola poi dagli spettri
% salvati, senza rileggere i log.

fprintf('\n=== 2. Misure su ogni volo ===\n');
chiavi = hov.sessione + "/" + hov.file;
parametri = [cfg.versioneMisure cfg.sogliaVolo cfg.margine cfg.durataMax cfg.nPSD cfg.bandaPicco];
fileCache = fullfile(cfg.cache, 'analisi_dataset.mat');
usaCache = false;
if isfile(fileCache) && ~cfg.ricalcola
    c = load(fileCache);
    usaCache = all(isfield(c, {'V', 'chiaviCache', 'parametriCache'})) && ...
        isequal(c.chiaviCache, chiavi) && isequal(c.parametriCache, parametri);
end
if usaCache
    V = c.V;
    fprintf('Misure lette dalla cache (%d voli).\n', numel(V));
else
    V = repmat(voloVuoto(), height(hov), 1);
    for i = 1:height(hov)
        fprintf('[%2d/%d] %s ... ', i, height(hov), chiavi(i));
        t0 = tic;
        try
            V(i) = analizzaVolo(fullfile(cfg.dati, hov.sessione(i), hov.file(i)), cfg);
            fprintf('ok (%.0f s)\n', toc(t0));
        catch err
            V(i).errore = string(err.message);
            fprintf('errore: %s\n', err.message);
        end
    end
    chiaviCache = chiavi;
    parametriCache = parametri;
    save(fileCache, 'V', 'chiaviCache', 'parametriCache');
end

voli = [hov(:, {'sessione', 'file', 'classe_pct', 'motore_danneggiato'}), ...
        struct2table(rmfield(V, {'f', 'P'}))];
ok = voli.errore == "";

% Frequenza di riferimento dei rotori: media dei sei motori per i voli sani,
% motore danneggiato per gli altri (lo sbilanciamento vibra alla sua rotazione).
rpm = vertcat(V.rpm);
voli.f_rif = mean(rpm, 2, 'omitnan') / 60;
dan = find(hov.danneggiato & ~isnan(hov.motore));
voli.f_rif(dan) = rpm(sub2ind(size(rpm), dan, hov.motore(dan))) / 60;
voli.rapporto_picco_rif = voli.fPicco ./ voli.f_rif;

% Il giroscopio dei FIFO è quello che PX4 usa per il controllo?
% 1 = sì, 0 = no, NaN = IMU usata da PX4 non registrata
voli.gyroFifoSelezionato = double(voli.idGyroFifo == voli.idGyroSelezionato);
voli.gyroFifoSelezionato(isnan(voli.idGyroFifo) | isnan(voli.idGyroSelezionato)) = NaN;

% Prima e seconda armonica, dagli spettri salvati
nV = height(voli);
voli.energia1x   = NaN(nV, 1);
voli.energia2x   = NaN(nV, 1);
voli.fPicco2x    = NaN(nV, 1);
voli.fPiccoLargo = NaN(nV, 1);
for i = find(ok)'
    [e1, e2, f2, fL] = armoniche(V(i).f, V(i).P, V(i).fPicco, cfg);
    voli.energia1x(i)   = e1;
    voli.energia2x(i)   = e2;
    voli.fPicco2x(i)    = f2;
    voli.fPiccoLargo(i) = fL;
end
voli.rapporto2x1x_dB = 10 * log10(voli.energia2x ./ voli.energia1x);

if any(~ok)
    fprintf('Voli con errori:\n');
    disp(voli(~ok, {'sessione', 'file', 'errore'}));
end
writetable(voli, fullfile(cfg.risultati, '2_misure_per_volo.csv'));

testo1x = sprintf('%.1f e %.1f', 1 - cfg.semiBanda, 1 + cfg.semiBanda);
testo2x = sprintf('%.1f e %.1f', 2 * (1 - cfg.semiBanda), 2 * (1 + cfg.semiBanda));
dizionario = {
    'sessione',             '-',        'cartella della sessione'
    'file',                 '-',        'nome del file .ulg'
    'classe_pct',           '%',        'danno della pala (0 = pale sane)'
    'motore_danneggiato',   '-',        'motore con la pala danneggiata (vuoto se sane)'
    'errore',               '-',        'messaggio di errore se il volo non è stato analizzato'
    'durataLog',            's',        'durata del log'
    'nInterruzioni',        '-',        'interruzioni di registrazione segnalate dal log'
    'durataInterruzioni',   's',        'durata totale delle interruzioni'
    'inizioHover',          's',        'inizio della finestra di hover analizzata (tempo dall''accensione)'
    'fineHover',            's',        'fine della finestra di hover analizzata'
    'rpm_1 ... rpm_6',      'RPM',      'giri mediani dei motori M1-M6 nella finestra, come registrati dagli ESC'
    'passoRpm',             'RPM',      'passo con cui variano gli RPM registrati'
    'poliParametro',        '-',        'parametri del log sul numero di poli dei motori, se presenti'
    'parGyroCutoff',        'Hz',       'parametro IMU_GYRO_CUTOFF: taglio del filtro passa basso del giroscopio elaborato da PX4'
    'parAccCutoff',         'Hz',       'parametro IMU_ACCEL_CUTOFF: taglio del filtro passa basso dell''accelerometro elaborato da PX4'
    'parGyroRateMax',       'Hz',       'parametro IMU_GYRO_RATEMAX: frequenza massima del giroscopio elaborato da PX4'
    'parSdlogProfile',      '-',        'parametro SDLOG_PROFILE: insieme di topic registrati (bit 8 e 9 = FIFO grezzi)'
    'campMinGyro',          'campioni', 'campioni per pacchetto FIFO del giroscopio, minimo'
    'campMaxGyro',          'campioni', 'campioni per pacchetto FIFO del giroscopio, massimo'
    'intervalloGyro',       'us',       'intervallo medio tra pacchetti del giroscopio, buchi esclusi'
    'fsDichiarata',         'Hz',       'frequenza dichiarata dai pacchetti (1/dt)'
    'fsPacchetti',          'Hz',       'campioni al secondo del giroscopio misurati con i tempi dei pacchetti'
    'buchiGyro',            'pacchetti','intervalli tra pacchetti del giroscopio oltre 1,5 volte il mediano'
    'pacchettiGyro',        'pacchetti','pacchetti del giroscopio nel log'
    'campMinAcc',           'campioni', 'campioni per pacchetto FIFO dell''accelerometro, minimo'
    'campMaxAcc',           'campioni', 'campioni per pacchetto FIFO dell''accelerometro, massimo'
    'fsPacchettiAcc',       'Hz',       'campioni al secondo dell''accelerometro misurati con i tempi dei pacchetti'
    'buchiAcc',             'pacchetti','intervalli tra pacchetti dell''accelerometro oltre 1,5 volte il mediano'
    'pacchettiAcc',         'pacchetti','pacchetti dell''accelerometro nel log'
    'quotaScalaGrossa',     '-',        'frazione di pacchetti dell''accelerometro con fondo scala ampio, nell''hover'
    'rawRateGyroPx4',       'Hz',       'gyro_raw_rate_hz dell''istanza 0 di vehicle_imu_status, mediana nell''hover'
    'rawRateAccPx4',        'Hz',       'accel_raw_rate_hz dell''istanza 0 di vehicle_imu_status, mediana nell''hover'
    'idGyroFifo',           '-',        'device_id del giroscopio dei FIFO (sensor_gyro_fifo #0)'
    'devGyroFifo',          '-',        'lo stesso device_id decodificato: tipo di bus, bus, indirizzo, tipo di dispositivo'
    'idAccFifo',            '-',        'device_id dell''accelerometro dei FIFO (sensor_accel_fifo #0)'
    'devAccFifo',           '-',        'lo stesso device_id decodificato'
    'idGyroSelezionato',    '-',        'device_id del giroscopio usato da PX4 nell''hover (sensors_status_imu), da cui deriva vehicle_angular_velocity'
    'devGyroSelezionato',   '-',        'lo stesso device_id decodificato'
    'idAccSelezionato',     '-',        'device_id dell''accelerometro usato da PX4 nell''hover (sensors_status_imu)'
    'istanzaImuGyro',       '-',        'istanza di vehicle_imu_status con lo stesso giroscopio dei FIFO'
    'rawRateGyroPx4Fifo',   'Hz',       'gyro_raw_rate_hz di quella istanza, mediana nell''hover'
    'istanzaImuAcc',        '-',        'istanza di vehicle_imu_status con lo stesso accelerometro dei FIFO'
    'rawRateAccPx4Fifo',    'Hz',       'accel_raw_rate_hz di quella istanza, mediana nell''hover'
    'fsCombined',           'Hz',       'frequenza di registrazione di sensor_combined nell''hover: messaggi / durata'
    'fsAttitude',           'Hz',       'frequenza di registrazione di vehicle_attitude nell''hover: messaggi / durata'
    'fsEsc',                'Hz',       'frequenza di registrazione di esc_status nell''hover: messaggi / durata'
    'fsAttuatori',          'Hz',       'frequenza di registrazione di actuator_motors nell''hover: messaggi / durata'
    'fPicco',               'Hz',       sprintf('picco del giroscopio FIFO tra %d e %d Hz (1x), con la frequenza dai pacchetti', cfg.bandaPicco)
    'fPiccoDichiarata',     'Hz',       'lo stesso picco, calcolato con la frequenza dichiarata'
    'fPiccoFiltrato',       'Hz',       sprintf('picco di vehicle_angular_velocity (tempi del controllore) tra %d e %d Hz', cfg.bandaPicco)
    'f_rif',                'Hz',       'RPM/60 di riferimento: media dei sei motori (sani) o motore danneggiato'
    'rapporto_picco_rif',   '-',        'fPicco / f_rif'
    'gyroFifoSelezionato',  '-',        '1 se il giroscopio dei FIFO è quello usato da PX4, 0 se no, vuoto se l''IMU usata non è registrata'
    'energia1x',            '(rad/s)^2', ['integrale della PSD del giroscopio FIFO tra ' testo1x ' volte fPicco']
    'energia2x',            '(rad/s)^2', ['integrale della PSD del giroscopio FIFO tra ' testo2x ' volte fPicco']
    'fPicco2x',             'Hz',       'massimo della PSD nella banda della 2x'
    'fPiccoLargo',          'Hz',       sprintf('massimo della PSD tra %d e %d Hz', cfg.bandaLarga)
    'rapporto2x1x_dB',      'dB',       '10 log10(energia2x / energia1x)'
    'GroupCount',           'voli',     'nelle tabelle per gruppo (5_armoniche, 6_frequenze, 6_parametri): voli nel gruppo'
    'min_, median_, max_<colonna>', 'come <colonna>', 'nelle tabelle per gruppo: minimo, mediana e massimo nel gruppo della colonna omonima di questa tabella'
    };
writetable(cell2table(dizionario, 'VariableNames', {'colonna', 'unita', 'descrizione'}), ...
    fullfile(cfg.risultati, '0_dizionario_colonne.csv'));
fprintf('Misure salvate in 2_misure_per_volo.csv (%d voli validi su %d).\n', nnz(ok), height(voli));

%% 3. Base dei tempi dei dati inerziali grezzi
% I topic sensor_gyro_fifo e sensor_accel_fifo contengono i campioni grezzi
% del sensore, raccolti a pacchetti; ogni pacchetto dichiara il passo tra i
% campioni (dt). Il numero di campioni al secondo misurato con l'orologio del
% controllore dice quanti campioni arrivano davvero: se non coincide con 1/dt,
% trattare la sequenza come uniforme a 1/dt sposta tutte le frequenze dello
% spettro dello stesso fattore. La verifica indipendente è il picco delle
% vibrazioni in vehicle_angular_velocity, che PX4 registra con i tempi del
% controllore: la frequenza giusta è quella che lo ritrova nello stesso punto.

fprintf('\n=== 3. Base dei tempi dei FIFO ===\n');
w = voli(ok, :);
fsDich = median(w.fsDichiarata);
fsPac  = median(w.fsPacchetti);
fprintf('Frequenza dichiarata (1/dt): %.1f Hz (valori distinti: %s)\n', fsDich, ...
    strjoin(string(unique(round(w.fsDichiarata, 1)))', ", "));
fprintf('Frequenza dai pacchetti, giroscopio: mediana %.1f Hz, da %.1f a %.1f Hz\n', ...
    fsPac, min(w.fsPacchetti), max(w.fsPacchetti));
fprintf('Rapporto dichiarata / pacchetti: %.4f\n', fsDich / fsPac);
fprintf('Campioni per pacchetto: giroscopio da %d a %d, accelerometro da %d a %d\n', ...
    min(w.campMinGyro), max(w.campMaxGyro), min(w.campMinAcc), max(w.campMaxAcc));
% Questi numeri contano i buchi, non i pacchetti persi: un'interruzione del log
% di molti pacchetti vale un buco solo. I campioni mancanti si misurano in
% uniforma_datalog.m, che conta i pacchetti persi dal tempo trascorso.
fprintf('Intervalli con un buco, in %% dei pacchetti: giroscopio %.3f%%, accelerometro %.2f%% (media sui voli)\n', ...
    100 * mean(w.buchiGyro ./ w.pacchettiGyro), 100 * mean(w.buchiAcc ./ w.pacchettiAcc));
rB = w.fPicco ./ w.fPiccoFiltrato;
rA = w.fPiccoDichiarata ./ w.fPiccoFiltrato;
fprintf('Picco FIFO / picco di vehicle_angular_velocity:\n');
fprintf('   con la frequenza dai pacchetti: mediana %.3f (da %.3f a %.3f)\n', median(rB, 'omitnan'), min(rB), max(rB));
fprintf('   con la frequenza dichiarata:    mediana %.3f (da %.3f a %.3f)\n', median(rA, 'omitnan'), min(rA), max(rA));
entro1 = abs(rB - 1) <= 0.01;
piuVicina = abs(rB - 1) < abs(rA - 1);
fprintf('   voli con i due picchi entro l''1%%, con la frequenza dai pacchetti: %d su %d\n', nnz(entro1), height(w));
fprintf('   voli in cui la frequenza dai pacchetti avvicina i picchi più di quella dichiarata: %d su %d\n', nnz(piuVicina), height(w));
fprintf('   voli oltre l''1%% (il massimo di vehicle_angular_velocity cade su un''altra riga dello spettro):\n');
disp(w(~entro1, {'sessione', 'file', 'fPicco', 'fPiccoFiltrato'}));
fprintf('Frequenze stimate da PX4 (vehicle_imu_status, istanza 0): giroscopio %.0f Hz, accelerometro %.0f Hz\n', ...
    median(w.rawRateGyroPx4, 'omitnan'), median(w.rawRateAccPx4, 'omitnan'));

% Da quale IMU vengono i FIFO. Il Pixhawk 6X ha tre IMU e PX4 identifica ogni
% sensore con un device_id (tipo di bus, bus, indirizzo, tipo di dispositivo;
% documentazione PX4, "Driver Development"). Si confronta il device_id dei FIFO
% con quello del giroscopio usato da PX4 (sensors_status_imu), da cui deriva
% vehicle_angular_velocity, e con le tre istanze di vehicle_imu_status. Le
% frequenze delle vibrazioni dei rotori sono le stesse per tutte le IMU della
% scheda, quindi il confronto dei picchi qui sopra vale comunque; le ampiezze
% invece si confrontano solo se l'IMU è la stessa.
fprintf('\nIMU dei FIFO e IMU usata da PX4:\n');
fprintf('   giroscopio dei FIFO:           %s\n', strjoin(unique(w.devGyroFifo)', " | "));
fprintf('   accelerometro dei FIFO:        %s\n', strjoin(unique(w.devAccFifo)', " | "));
fprintf('   giroscopio usato da PX4, voli per IMU:\n');
disp(groupcounts(w, 'devGyroSelezionato'));
fprintf('   giroscopio dei FIFO = giroscopio usato da PX4: %d voli su %d (IMU usata non registrata in %d)\n', ...
    nnz(w.gyroFifoSelezionato == 1), height(w), nnz(isnan(w.gyroFifoSelezionato)));
fprintf('   istanza di vehicle_imu_status con il giroscopio dei FIFO: %s; con l''accelerometro dei FIFO: %s\n', ...
    strjoin(string(unique(rmmissing(w.istanzaImuGyro)))', ", "), ...
    strjoin(string(unique(rmmissing(w.istanzaImuAcc)))', ", "));
fprintf('   frequenze stimate da PX4 per quelle istanze: giroscopio %.0f Hz, accelerometro %.0f Hz\n', ...
    median(w.rawRateGyroPx4Fifo, 'omitnan'), median(w.rawRateAccPx4Fifo, 'omitnan'));

%% 4. Due voli di esempio
% Figure per la presentazione, su due voli della stessa sessione (stesso giorno,
% stessa configurazione): intervalli tra pacchetti, spettri del giroscopio con le
% due frequenze di campionamento a confronto con vehicle_angular_velocity, e
% andamento della scala dell'accelerometro durante il volo.

fprintf('\n=== 4. Voli di esempio ===\n');
for e = 1:size(cfg.esempi, 1)
    chiave = cfg.esempi(e, 1) + "/" + cfg.esempi(e, 2);
    i = find(chiavi == chiave, 1);
    if isempty(i) || ~ok(i)
        fprintf('%s non disponibile tra i voli analizzati: salto.\n', chiave);
        continue
    end
    if hov.danneggiato(i)
        descr = sprintf('%s, pala di %s al %d%%', chiave, hov.motore_danneggiato(i), hov.classe_pct(i));
    else
        descr = sprintf('%s, pale sane', chiave);
    end
    pref = sprintf('4_esempio%d_', e);
    fprintf('%s\n', descr);

    u = ulogreader(fullfile(cfg.dati, cfg.esempi(e, 1), cfg.esempi(e, 2)));
    dati = readTopicMsgs(u, 'TopicNames', {'sensor_gyro_fifo', 'sensor_accel_fifo', 'vehicle_angular_velocity'});
    gyr = prendi(dati, "sensor_gyro_fifo");
    acc = prendi(dati, "sensor_accel_fifo");
    av  = prendi(dati, "vehicle_angular_velocity");
    w0 = V(i).inizioHover;  w1 = V(i).fineHover;
    g = statFifo(gyr);  a = statFifo(acc);

    % Intervalli tra pacchetti consecutivi
    fig = nuovaFigura(1000, 420);
    tl = tiledlayout(fig, 1, 2, 'TileSpacing', 'compact');
    title(tl, descr, 'Interpreter', 'none');
    for h = 1:2
        if h == 1, r = g; nome = 'giroscopio'; else, r = a; nome = 'accelerometro'; end
        ax = nexttile(tl);
        histogram(ax, r.dts * 1e6, 'BinLimits', [800 2200], 'BinWidth', 5);
        hold(ax, 'on'); grid(ax, 'on'); set(ax, 'YScale', 'log');
        xline(ax, r.campMax * 1e6 / r.fsDichiarata, '--', sprintf('%d \\times dt dichiarato', r.campMax), 'LineWidth', 1.2);
        xline(ax, r.intervallo * 1e6, '-', 'media reale', 'LineWidth', 1.2);
        xlabel(ax, 'intervallo tra pacchetti [\mus]'); ylabel(ax, 'pacchetti');
        title(ax, sprintf('%s: %d pacchetti, %d mancanti', nome, r.pacchetti, r.buchi));
    end
    salvaFigura(fig, cfg, [pref 'intervalli_pacchetti']);

    % Spettri del giroscopio: stessa sequenza di campioni, due frequenze di campionamento
    [X, t] = spacchetta(gyr, 1 / g.fsPacchetti);
    sel = t >= w0 & t <= w1;
    [PB, fB] = psdTotale(X(sel, :), g.fsPacchetti, cfg.nPSD);
    fA = fB * g.fsDichiarata / g.fsPacchetti;
    tv = tempoSample(av);
    selv = tv >= w0 & tv <= w1;
    [Pv, fv] = psdSuGriglia(tv(selv), double(av.xyz(selv, :)), 1000, 2048);

    fig = nuovaFigura(1100, 500);
    semilogy(fA, PB, 'LineWidth', 0.8, 'DisplayName', sprintf('FIFO con la frequenza dichiarata (%.1f Hz)', g.fsDichiarata));
    hold on; grid on;
    semilogy(fB, PB, 'LineWidth', 0.8, 'DisplayName', sprintf('FIFO con la frequenza dai pacchetti (%.1f Hz)', g.fsPacchetti));
    semilogy(fv, Pv, 'LineWidth', 1.2, 'DisplayName', 'vehicle\_angular\_velocity (tempi del controllore, filtrata a bordo)');
    fMot = V(i).rpm / 60;
    yl = ylim;
    patch([min(fMot) max(fMot) max(fMot) min(fMot)], [yl(1) yl(1) yl(2) yl(2)], [0.5 0.5 0.5], ...
        'FaceAlpha', 0.15, 'EdgeColor', 'none', 'DisplayName', 'RPM/60 registrati dagli ESC (6 motori)');
    xline(2 * V(i).fPicco, ':', '2 \times picco', 'LineWidth', 1, 'HandleVisibility', 'off', ...
        'LabelVerticalAlignment', 'bottom');
    ylim(yl); xlim([0 400]);
    xlabel('frequenza [Hz]'); ylabel('PSD [(rad/s)^2/Hz]');
    legend('Location', 'northeast');
    title(sprintf('%s: picchi a %.1f Hz (dichiarata), %.1f Hz (pacchetti), %.1f Hz (vehicle_angular_velocity)', ...
        descr, V(i).fPiccoDichiarata, V(i).fPicco, V(i).fPiccoFiltrato), 'Interpreter', 'none');
    salvaFigura(fig, cfg, [pref 'spettri']);

    % Scala dell'accelerometro: quota di pacchetti a fondo scala ampio, secondo per secondo
    ta = tempoSample(acc);
    grossa = double(double(acc.scale) > min(double(acc.scale)));
    [Xa, tA] = spacchetta(acc, 1 / a.fsPacchetti);
    bordi = floor(min(ta)):1:ceil(max(ta));
    tc = bordi(1:end-1) + 0.5;
    [~, ~, b1] = histcounts(ta, bordi);
    [~, ~, b2] = histcounts(tA, bordi);
    quota = accumarray(b1(b1 > 0), grossa(b1 > 0), [numel(tc) 1], @mean, NaN);
    vib = accumarray(b2(b2 > 0), vecnorm(Xa(b2 > 0, :), 2, 2), [numel(tc) 1], @std, NaN);

    fig = nuovaFigura(1000, 520);
    tl = tiledlayout(fig, 2, 1, 'TileSpacing', 'compact');
    title(tl, descr, 'Interpreter', 'none');
    ax = nexttile(tl);
    plot(ax, tc, vib, 'LineWidth', 1); grid(ax, 'on');
    xregion(ax, w0, w1, 'FaceAlpha', 0.1);
    ylabel(ax, 'dev. std di |a| [m/s^2]');
    title(ax, 'Intensità delle vibrazioni (accelerometro FIFO), per secondo');
    ax = nexttile(tl);
    plot(ax, tc, 100 * quota, 'LineWidth', 1); grid(ax, 'on');
    xregion(ax, w0, w1, 'FaceAlpha', 0.1);
    ylabel(ax, '% pacchetti'); xlabel(ax, 'tempo [s]'); ylim(ax, [0 100]);
    title(ax, 'Pacchetti con fondo scala ampio (scala più grossa), per secondo');
    salvaFigura(fig, cfg, [pref 'scala_accelerometro']);
end

%% 5. Frequenza delle vibrazioni e giri dei motori
% Una pala accorciata sposta il baricentro dell'elica fuori dall'asse. Una massa
% eccentrica m a distanza e dall'asse, che ruota con velocità angolare Omega,
% genera una forza centrifuga di modulo m*e*Omega^2 che ruota con l'elica: le sue
% componenti nel piano del rotore sono m*e*Omega^2*cos(Omega*t) e
% m*e*Omega^2*sin(Omega*t), sinusoidi alla frequenza di rotazione
% f = Omega/(2*pi) = RPM/60 (prima armonica, 1x). Anche la differenza di spinta
% tra la pala corta e l'altra ruota con l'elica e agisce alla stessa frequenza.
% Il paper UAV-FD (sez. II-B) collega invece lo sbilanciamento delle pale alla
% seconda armonica (2x); con eliche a due pale (ipotesi) una componente a 2x è
% attesa anche a pale sane, perché le pale passano sopra il braccio due volte per
% giro. Per questo si misurano entrambe e si confrontano tra le classi.
% Se il picco dominante segue i giri dei motori da un volo all'altro, la sua
% origine è nei rotori; il rapporto tra picco e RPM/60 dice se i giri registrati
% sono in scala. PX4 ricava gli RPM dai giri elettrici (eRPM) dividendo per il
% numero di coppie polari impostato: il passo con cui variano gli RPM registrati
% lo rivela, se gli ESC trasmettono gli eRPM in unità da 100 (ipotesi sul protocollo).

fprintf('\n=== 5. Vibrazioni e giri dei motori ===\n');
colori = [0 0.447 0.741; 0.929 0.694 0.125; 0.85 0.325 0.098];
classi = [0 5 10];
nomiClassi = ["pale sane" "pala al 5%" "pala al 10%"];
marcatori = 'osd^v';

% Spettri di tutti i voli di una sessione, per classe
sess = cfg.esempi(1, 1);
fig = nuovaFigura(1100, 500);
hLeg = gobjects(1, 3);
for i = find(ok & hov.sessione == sess)'
    c = find(classi == hov.classe_pct(i));
    hl = semilogy(V(i).f, V(i).P, 'Color', colori(c, :), 'LineWidth', 0.8);
    hold on;
    hLeg(c) = hl;
end
grid on; xlim([0 400]);
xlabel('frequenza [Hz]'); ylabel('PSD [(rad/s)^2/Hz]');
valide = isgraphics(hLeg);
legend(hLeg(valide), cellstr(nomiClassi(valide)), 'Location', 'northeast');
title(sprintf('Giroscopio FIFO, sessione %s: un volo per curva', sess));
salvaFigura(fig, cfg, '5_spettri_sessione');

% Picco dominante contro RPM/60
sel = ok & isfinite(voli.f_rif) & isfinite(voli.fPicco);
x = voli.f_rif(sel);  y = voli.fPicco(sel);
cl = hov.classe_pct(sel);  se = hov.sessione(sel);
kTutti = sum(x .* y) / sum(x .^ 2);           % retta per l'origine, minimi quadrati
kSani  = sum(x(cl == 0) .* y(cl == 0)) / sum(x(cl == 0) .^ 2);
kDann  = sum(x(cl > 0) .* y(cl > 0)) / sum(x(cl > 0) .^ 2);
rho = corr(x, y);
passo = median(voli.passoRpm(ok), 'omitnan');
coppieImpostate = 100 / passo;
fprintf('Picco / RPM/60: tutti %.3f, sani %.3f, danneggiati %.3f; correlazione %.3f\n', kTutti, kSani, kDann, rho);
fprintf('Passo degli RPM registrati: %.2f RPM -> coppie polari usate da PX4: %.2f\n', passo, coppieImpostate);
fprintf('Coppie polari compatibili con le vibrazioni: %.2f\n', coppieImpostate / kTutti);
fprintf('Parametri sui poli nel log: %s\n', strjoin(unique(voli.poliParametro(ok))', " | "));

fig = nuovaFigura(800, 600);
sessU = unique(se);
for s = 1:numel(sessU)
    for c = 1:3
        r = se == sessU(s) & cl == classi(c);
        if any(r)
            scatter(x(r), y(r), 50, colori(c, :), marcatori(s), 'filled', ...
                'DisplayName', sessU(s) + ", " + nomiClassi(c));
            hold on;
        end
    end
end
xx = [min(x) * 0.95, max(x) * 1.05];
plot(xx, xx, 'k:', 'DisplayName', 'picco = RPM/60');
plot(xx, kTutti * xx, 'k-', 'DisplayName', sprintf('retta stimata: picco = %.3f \\times RPM/60', kTutti));
grid on; xlabel('RPM/60 registrati [Hz]'); ylabel('picco del giroscopio FIFO [Hz]');
legend('Location', 'northwest');
title('Frequenza delle vibrazioni contro giri dei motori');
salvaFigura(fig, cfg, '5_picco_contro_rpm');

% Prima e seconda armonica. Energia = integrale della PSD in una banda di
% +-cfg.semiBanda attorno al picco 1x e al suo doppio. È un'esplorazione su
% tutti i voli insieme, non una validazione: serve a decidere quali famiglie di
% feature calcolare, non a fissare soglie.
sel2 = ok & isfinite(voli.rapporto2x1x_dB);
f1  = voli.fPicco(sel2);
f2  = voli.fPicco2x(sel2);
r21 = voli.rapporto2x1x_dB(sel2);
cl2 = hov.classe_pct(sel2);  se2 = hov.sessione(sel2);
rL = voli.fPiccoLargo(sel2) ./ f1;
alla1x = abs(rL - 1) <= cfg.semiBanda;
alla2x = abs(rL / 2 - 1) <= cfg.semiBanda;
fprintf('\nSeconda armonica (esplorazione su tutti i voli, non è una validazione):\n');
fprintf('   picco nella banda della 2x / picco 1x: mediana %.3f (da %.3f a %.3f)\n', ...
    median(f2 ./ f1), min(f2 ./ f1), max(f2 ./ f1));
fprintf('   picco più alto tra %g e %g Hz: alla 1x in %d voli, alla 2x in %d, altrove in %d\n', ...
    cfg.bandaLarga, nnz(alla1x), nnz(alla2x), nnz(~alla1x & ~alla2x));
fprintf('   energia 2x / energia 1x, mediana: pale sane %.1f dB, pala danneggiata %.1f dB\n', ...
    median(r21(cl2 == 0)), median(r21(cl2 > 0)));
rho2 = corr(f1, f2);
vicini2x = abs(f2 ./ f1 / 2 - 1) <= 0.01;
fprintf('   correlazione tra picco 1x e picco nella banda della 2x: %.2f\n', rho2);
fprintf('   picco della banda 2x entro l''1%% dal doppio del picco 1x: %d voli su %d\n', nnz(vicini2x), numel(f1));
tabArm = table(se2, cl2, voli.energia1x(sel2), voli.energia2x(sel2), r21, ...
    'VariableNames', {'sessione', 'classe_pct', 'energia1x', 'energia2x', 'rapporto2x1x_dB'});
arm = groupsummary(tabArm, {'sessione', 'classe_pct'}, {'min', 'median', 'max'}, {'energia1x', 'energia2x', 'rapporto2x1x_dB'});
fprintf('Minimo, mediana e massimo per sessione e classe (stessa classe in sessioni diverse = effetto della sessione):\n');
disp(arm);
writetable(arm, fullfile(cfg.risultati, '5_armoniche_per_sessione.csv'));

fig = nuovaFigura(1200, 480);
tl = tiledlayout(fig, 1, 2, 'TileSpacing', 'compact');
title(tl, 'Prima e seconda armonica delle vibrazioni (giroscopio FIFO, hover)');
ax = nexttile(tl); hold(ax, 'on'); grid(ax, 'on');
sessU2 = unique(se2);
for s = 1:numel(sessU2)
    r = se2 == sessU2(s);
    scatter(ax, f1(r), f2(r), 40, 'k', marcatori(s), 'DisplayName', sessU2(s));
end
xx = [min(f1) * 0.95, max(f1) * 1.05];
plot(ax, xx, 2 * xx, 'k:', 'DisplayName', 'picco 2x = 2 \times picco 1x');
xlabel(ax, 'picco 1x [Hz]'); ylabel(ax, 'picco nella banda della 2x [Hz]');
legend(ax, 'Location', 'northwest');
title(ax, 'Il picco della 2x sta al doppio della 1x?');
ax = nexttile(tl); hold(ax, 'on'); grid(ax, 'on');
sfas = linspace(-0.2, 0.2, numel(sessU2));     % sfasamento orizzontale per sessione, solo grafico
for s = 1:numel(sessU2)
    for c = 1:3
        r = se2 == sessU2(s) & cl2 == classi(c);
        if any(r)
            scatter(ax, c + sfas(s) + zeros(nnz(r), 1), r21(r), 50, colori(c, :), marcatori(s), 'filled', ...
                'DisplayName', sessU2(s) + ", " + nomiClassi(c));
        end
    end
end
set(ax, 'XTick', 1:3, 'XTickLabel', nomiClassi); xlim(ax, [0.5 3.5]);
ylabel(ax, 'energia 2x / energia 1x [dB]');
legend(ax, 'Location', 'eastoutside');
title(ax, 'Peso della 2x rispetto alla 1x, per classe e sessione');
salvaFigura(fig, cfg, '5_seconda_armonica');

%% 6. Frequenze di registrazione nelle diverse sessioni
% Se la frequenza con cui un topic è registrato cambia da una sessione all'altra,
% ogni feature che ne dipende porta con sé l'impronta della sessione. Le
% frequenze sono misurate nell'hover come messaggi registrati / durata.

fprintf('\n=== 6. Frequenze di registrazione per sessione ===\n');
freq = groupsummary(voli(ok, :), 'sessione', 'median', ...
    {'fsCombined', 'fsAttitude', 'fsAttuatori', 'fsEsc', 'fsPacchetti'});
disp(freq);
writetable(freq, fullfile(cfg.risultati, '6_frequenze_per_sessione.csv'));

% Configurazione del logging e dei filtri: deve essere la stessa in tutti i voli,
% altrimenti diventa anch'essa un'impronta della sessione
nomiPar = {'parGyroCutoff', 'parAccCutoff', 'parGyroRateMax', 'parSdlogProfile'};
parSess = groupsummary(voli(ok, :), 'sessione', {'min', 'max'}, nomiPar);
fprintf('Parametri di logging e filtri, minimo e massimo per sessione:\n');
disp(parSess);
writetable(parSess, fullfile(cfg.risultati, '6_parametri_per_sessione.csv'));
parCostanti = all(cellfun(@(c) numel(unique(rmmissing(w.(c)))) == 1, nomiPar));
fprintf('Parametri uguali in tutti i voli: %s\n', string(parCostanti));

fig = nuovaFigura(800, 420);
bar(categorical(freq.sessione), [freq.median_fsCombined freq.median_fsAttitude freq.median_fsEsc]);
legend({'sensor\_combined', 'vehicle\_attitude', 'esc\_status'}, 'Location', 'northeast');
ylabel('frequenza mediana [Hz]'); grid on;
title('Frequenze di registrazione per sessione');
salvaFigura(fig, cfg, '6_frequenze_per_sessione');

%% 7. Indicatori di sintesi
% Le grandezze che riassumono le sezioni 1-6, raccolte in una sola tabella con
% unità e descrizione. Insieme alle altre tabelle e alle figure sono la base del
% documento di analisi del dataset (docs/analisi-dataset).

fprintf('\n=== 7. Indicatori di sintesi ===\n');
quotaGyro = 100 * mean(w.buchiGyro ./ w.pacchettiGyro);
quotaAcc  = 100 * mean(w.buchiAcc ./ w.pacchettiAcc);
ind = {
    'dataset',       'voli_registro',                 height(reg),        'voli', 'voli elencati nel registro, compresa la sessione esclusa'
    'dataset',       'voli_hover',                    height(hov),        'voli', 'voli con uso_proposto = nucleo_hover'
    'dataset',       'voli_hover_sani',               sum(conf.sani),     'voli', 'voli di hover con pale sane'
    'dataset',       'voli_hover_pala_5',             sum(conf.pala_5),   'voli', 'voli di hover con una pala danneggiata al 5%'
    'dataset',       'voli_hover_pala_10',            sum(conf.pala_10),  'voli', 'voli di hover con una pala danneggiata al 10%'
    'dataset',       'voli_analizzati',               nnz(ok),            'voli', 'voli di hover analizzati senza errori'
    'base_tempi',    'fs_dichiarata',                 fsDich,             'Hz',   'frequenza dichiarata dai pacchetti FIFO (1/dt)'
    'base_tempi',    'fs_pacchetti_mediana',          fsPac,              'Hz',   'campioni al secondo misurati con i tempi dei pacchetti (giroscopio), mediana sui voli'
    'base_tempi',    'fs_pacchetti_min',              min(w.fsPacchetti), 'Hz',   'come sopra, valore minimo sui voli'
    'base_tempi',    'fs_pacchetti_max',              max(w.fsPacchetti), 'Hz',   'come sopra, valore massimo sui voli'
    'base_tempi',    'rapporto_dichiarata_pacchetti', fsDich / fsPac,     '-',    'fattore di cui si spostano le frequenze usando la frequenza dichiarata'
    'base_tempi',    'campioni_pacchetto_min',        min(w.campMinGyro), 'campioni', 'campioni per pacchetto del giroscopio, minimo'
    'base_tempi',    'campioni_pacchetto_max',        max(w.campMaxGyro), 'campioni', 'campioni per pacchetto del giroscopio, massimo'
    'base_tempi',    'intervalli_con_buco_gyro',      quotaGyro,          '%',    'intervalli tra pacchetti del giroscopio con un buco, in % dei pacchetti, media sui voli: conta i buchi, non i pacchetti persi (campioni mancanti: uniforma_datalog.m)'
    'base_tempi',    'intervalli_con_buco_acc',       quotaAcc,           '%',    'come sopra, accelerometro'
    'base_tempi',    'picco_su_riferimento_pacchetti', median(rB, 'omitnan'), '-', 'picco FIFO (frequenza dai pacchetti) / picco di vehicle_angular_velocity, mediana'
    'base_tempi',    'picco_su_riferimento_dichiarata', median(rA, 'omitnan'), '-', 'picco FIFO (frequenza dichiarata) / picco di vehicle_angular_velocity, mediana'
    'base_tempi',    'fs_px4_gyro',                   median(w.rawRateGyroPx4, 'omitnan'), 'Hz', 'gyro_raw_rate_hz dell''istanza 0 di vehicle_imu_status, mediana'
    'base_tempi',    'fs_px4_acc',                    median(w.rawRateAccPx4, 'omitnan'),  'Hz', 'accel_raw_rate_hz dell''istanza 0 di vehicle_imu_status, mediana'
    'base_tempi',    'fs_px4_gyro_stessa_imu',        median(w.rawRateGyroPx4Fifo, 'omitnan'), 'Hz', 'gyro_raw_rate_hz dell''istanza di vehicle_imu_status con il giroscopio dei FIFO, mediana'
    'base_tempi',    'fs_px4_acc_stessa_imu',         median(w.rawRateAccPx4Fifo, 'omitnan'),  'Hz', 'accel_raw_rate_hz dell''istanza di vehicle_imu_status con l''accelerometro dei FIFO, mediana'
    'base_tempi',    'voli_picchi_entro_1pct',        nnz(entro1),        'voli', 'voli con picco FIFO (frequenza dai pacchetti) entro l''1% dal picco di vehicle_angular_velocity'
    'base_tempi',    'voli_pacchetti_piu_vicina',     nnz(piuVicina),     'voli', 'voli in cui la frequenza dai pacchetti avvicina i due picchi più di quella dichiarata'
    'imu',           'voli_gyro_fifo_selezionato',    nnz(w.gyroFifoSelezionato == 1), 'voli', 'voli in cui il giroscopio dei FIFO è quello usato da PX4 (sensors_status_imu)'
    'imu',           'voli_imu_px4_non_registrata',   nnz(isnan(w.gyroFifoSelezionato)), 'voli', 'voli in cui l''IMU usata da PX4 non è registrata'
    'imu',           'istanza_imu_status_gyro_fifo',  mode(w.istanzaImuGyro), '-',  'istanza di vehicle_imu_status con il giroscopio dei FIFO (la più frequente)'
    'scala_acc',     'quota_scala_ampia',             100 * median(w.quotaScalaGrossa, 'omitnan'), '%', 'pacchetti dell''accelerometro con fondo scala ampio durante l''hover, mediana'
    'rotori',        'rapporto_picco_rpm',            kTutti,             '-',    'pendenza della retta per l''origine picco = k * RPM/60, tutti i voli'
    'rotori',        'rapporto_picco_rpm_sani',       kSani,              '-',    'come sopra, solo voli sani (RPM/60 medio dei sei motori)'
    'rotori',        'rapporto_picco_rpm_danneggiati', kDann,             '-',    'come sopra, solo voli danneggiati (RPM/60 del motore danneggiato)'
    'rotori',        'correlazione_picco_rpm',        rho,                '-',    'correlazione di Pearson tra picco e RPM/60'
    'rotori',        'passo_rpm',                     passo,              'RPM',  'passo con cui variano gli RPM registrati, mediana sui voli'
    'rotori',        'coppie_polari_px4',             coppieImpostate,    '-',    'coppie polari usate da PX4, se gli eRPM arrivano in unità da 100 (ipotesi)'
    'rotori',        'coppie_polari_compatibili',     coppieImpostate / kTutti, '-', 'coppie polari che porterebbero il rapporto picco/RPM a 1'
    'rotori',        'rapporto_picco2x_picco1x',      median(f2 ./ f1),   '-',    'picco nella banda della 2x / picco 1x, mediana sui voli'
    'rotori',        'correlazione_picco1x_picco2x',  rho2,               '-',    'correlazione di Pearson tra picco 1x e picco nella banda della 2x'
    'rotori',        'voli_picco2x_entro_1pct',       nnz(vicini2x),      'voli', 'voli con il picco della banda 2x entro l''1% dal doppio del picco 1x'
    'rotori',        'voli_picco_dominante_1x',       nnz(alla1x),        'voli', sprintf('voli in cui il picco più alto tra %d e %d Hz è alla 1x', cfg.bandaLarga)
    'rotori',        'voli_picco_dominante_2x',       nnz(alla2x),        'voli', sprintf('voli in cui il picco più alto tra %d e %d Hz è alla 2x', cfg.bandaLarga)
    'rotori',        'rapporto_2x_1x_sani',           median(r21(cl2 == 0)), 'dB', 'energia 2x / energia 1x, mediana sui voli sani'
    'rotori',        'rapporto_2x_1x_danneggiati',    median(r21(cl2 > 0)),  'dB', 'energia 2x / energia 1x, mediana sui voli danneggiati'
    'registrazione', 'fs_sensor_combined_min',        min(freq.median_fsCombined), 'Hz', 'frequenza mediana di sensor_combined, sessione più lenta'
    'registrazione', 'fs_sensor_combined_max',        max(freq.median_fsCombined), 'Hz', 'frequenza mediana di sensor_combined, sessione più veloce'
    'registrazione', 'fs_vehicle_attitude_min',       min(freq.median_fsAttitude), 'Hz', 'frequenza mediana di vehicle_attitude, sessione più lenta'
    'registrazione', 'fs_vehicle_attitude_max',       max(freq.median_fsAttitude), 'Hz', 'frequenza mediana di vehicle_attitude, sessione più veloce'
    'registrazione', 'fs_esc_min',                    min(freq.median_fsEsc),      'Hz', 'frequenza mediana di esc_status, sessione più lenta'
    'registrazione', 'fs_esc_max',                    max(freq.median_fsEsc),      'Hz', 'frequenza mediana di esc_status, sessione più veloce'
    'configurazione', 'parametri_costanti',           double(parCostanti),         '-',  '1 se IMU_GYRO_CUTOFF, IMU_ACCEL_CUTOFF, IMU_GYRO_RATEMAX e SDLOG_PROFILE sono uguali in tutti i voli'
    };
ind = cell2table(ind, 'VariableNames', {'sezione', 'indicatore', 'valore', 'unita', 'descrizione'});
disp(ind(:, 1:4));
writetable(ind, fullfile(cfg.risultati, '7_indicatori.csv'));
fprintf('\nRisultati in %s\n', cfg.risultati);

%% Funzioni locali

function s = voloVuoto()
% Struttura delle misure di un volo, con tutti i campi a valore mancante
s = struct('errore', "", 'durataLog', NaN, 'nInterruzioni', NaN, 'durataInterruzioni', NaN, ...
    'inizioHover', NaN, 'fineHover', NaN, 'rpm', NaN(1, 6), 'passoRpm', NaN, 'poliParametro', "", ...
    'parGyroCutoff', NaN, 'parAccCutoff', NaN, 'parGyroRateMax', NaN, 'parSdlogProfile', NaN, ...
    'campMinGyro', NaN, 'campMaxGyro', NaN, 'intervalloGyro', NaN, 'fsDichiarata', NaN, ...
    'fsPacchetti', NaN, 'buchiGyro', NaN, 'pacchettiGyro', NaN, ...
    'campMinAcc', NaN, 'campMaxAcc', NaN, 'fsPacchettiAcc', NaN, 'buchiAcc', NaN, 'pacchettiAcc', NaN, ...
    'quotaScalaGrossa', NaN, 'rawRateGyroPx4', NaN, 'rawRateAccPx4', NaN, ...
    'idGyroFifo', NaN, 'devGyroFifo', "", 'idAccFifo', NaN, 'devAccFifo', "", ...
    'idGyroSelezionato', NaN, 'devGyroSelezionato', "", 'idAccSelezionato', NaN, ...
    'istanzaImuGyro', NaN, 'rawRateGyroPx4Fifo', NaN, 'istanzaImuAcc', NaN, 'rawRateAccPx4Fifo', NaN, ...
    'fsCombined', NaN, 'fsAttitude', NaN, 'fsEsc', NaN, 'fsAttuatori', NaN, ...
    'fPicco', NaN, 'fPiccoDichiarata', NaN, 'fPiccoFiltrato', NaN, 'f', [], 'P', []);
end

function s = analizzaVolo(f, cfg)
% Misure di un volo (vedi sezione 2)
s = voloVuoto();
u = ulogreader(f);
s.durataLog = seconds(u.EndTime - u.StartTime);
d = u.DropoutIntervals;
s.nInterruzioni = size(d, 1);
s.durataInterruzioni = 0;
if ~isempty(d)
    s.durataInterruzioni = seconds(sum(d(:, 2) - d(:, 1)));
end

richiesti = ["sensor_gyro_fifo" "sensor_accel_fifo" "esc_status" "vehicle_imu_status" ...
             "vehicle_angular_velocity" "sensor_combined" "vehicle_attitude" "actuator_motors" ...
             "sensors_status_imu" "sensor_selection"];
try
    richiesti = richiesti(ismember(richiesti, string(u.AvailableTopics.TopicNames)));
catch
end
dati = readTopicMsgs(u, 'TopicNames', cellstr(richiesti));

par = readParameters(u);
nomiPar = string(par{:, 1});
selPol = (startsWith(nomiPar, "DSHOT") | startsWith(nomiPar, "MOT")) & contains(nomiPar, "POL");
s.poliParametro = strjoin((nomiPar(selPol) + "=" + string(par{selPol, 2}))', " ");
s.parGyroCutoff   = valoreParametro(par, nomiPar, "IMU_GYRO_CUTOFF");
s.parAccCutoff    = valoreParametro(par, nomiPar, "IMU_ACCEL_CUTOFF");
s.parGyroRateMax  = valoreParametro(par, nomiPar, "IMU_GYRO_RATEMAX");
s.parSdlogProfile = valoreParametro(par, nomiPar, "SDLOG_PROFILE");

% Tratto di hover e giri dei motori
esc = prendi(dati, "esc_status");
[rpm, motori] = leggiRpm(esc);
tEsc = seconds(esc.Properties.RowTimes);
[w0, w1] = finestraHover(tEsc, rpm, cfg);
s.inizioHover = w0;  s.fineHover = w1;
s.rpm(motori) = median(rpm(tEsc >= w0 & tEsc <= w1, :), 1);
s.passoRpm = passoQuantizzazione(rpm);

% Base dei tempi dei FIFO
gyr = prendi(dati, "sensor_gyro_fifo");
acc = prendi(dati, "sensor_accel_fifo");
g = statFifo(gyr);
a = statFifo(acc);
s.campMinGyro = g.campMin;   s.campMaxGyro = g.campMax;   s.intervalloGyro = g.intervallo * 1e6;
s.fsDichiarata = g.fsDichiarata;   s.fsPacchetti = g.fsPacchetti;
s.buchiGyro = g.buchi;       s.pacchettiGyro = g.pacchetti;
s.campMinAcc = a.campMin;    s.campMaxAcc = a.campMax;    s.fsPacchettiAcc = a.fsPacchetti;
s.buchiAcc = a.buchi;        s.pacchettiAcc = a.pacchetti;

% Scala dell'accelerometro nel tratto di hover
ta = tempoSample(acc);
sc = double(acc.scale);
s.quotaScalaGrossa = mean(sc(ta >= w0 & ta <= w1) > min(sc));

% Frequenze stimate da PX4, istanza 0
st = prendi(dati, "vehicle_imu_status");
if ~isempty(st)
    tst = seconds(st.Properties.RowTimes);
    inW = tst >= w0 & tst <= w1;
    s.rawRateGyroPx4 = median(double(st.gyro_raw_rate_hz(inW)));
    s.rawRateAccPx4  = median(double(st.accel_raw_rate_hz(inW)));
end

% IMU dei FIFO e IMU usata da PX4 (vedi sezione 3)
s.idGyroFifo  = mode(double(gyr.device_id));
s.idAccFifo   = mode(double(acc.device_id));
s.devGyroFifo = decodificaDeviceId(s.idGyroFifo);
s.devAccFifo  = decodificaDeviceId(s.idAccFifo);
% IMU usata da PX4: sensors_status_imu (5 Hz) indica il giroscopio e
% l'accelerometro primari; si prende il valore più frequente nell'hover.
% sensor_selection, registrato solo in alcuni log, resta come riserva.
ssi = prendi(dati, "sensors_status_imu");
ss  = prendi(dati, "sensor_selection");
if ~isempty(ssi)
    tsi = seconds(ssi.Properties.RowTimes);
    inW = tsi >= w0 & tsi <= w1;
    s.idGyroSelezionato = mode(double(ssi.gyro_device_id_primary(inW)));
    s.idAccSelezionato  = mode(double(ssi.accel_device_id_primary(inW)));
elseif ~isempty(ss)
    k = find(seconds(ss.Properties.RowTimes) <= w1, 1, 'last');    % selezione in vigore nell'hover
    if isempty(k), k = 1; end
    s.idGyroSelezionato = double(ss.gyro_device_id(k));
    s.idAccSelezionato  = double(ss.accel_device_id(k));
end
s.devGyroSelezionato = decodificaDeviceId(s.idGyroSelezionato);
imu = dati(string(dati.TopicNames) == "vehicle_imu_status", :);
for r = 1:height(imu)
    st = imu.TopicMessages{r};
    tst = seconds(st.Properties.RowTimes);
    inW = tst >= w0 & tst <= w1;
    if mode(double(st.gyro_device_id)) == s.idGyroFifo
        s.istanzaImuGyro = double(imu.InstanceID(r));
        s.rawRateGyroPx4Fifo = median(double(st.gyro_raw_rate_hz(inW)));
    end
    if mode(double(st.accel_device_id)) == s.idAccFifo
        s.istanzaImuAcc = double(imu.InstanceID(r));
        s.rawRateAccPx4Fifo = median(double(st.accel_raw_rate_hz(inW)));
    end
end

% Frequenze di registrazione
s.fsCombined  = frequenzaTopic(prendi(dati, "sensor_combined"), w0, w1);
s.fsAttitude  = frequenzaTopic(prendi(dati, "vehicle_attitude"), w0, w1);
s.fsEsc       = frequenzaTopic(esc, w0, w1);
s.fsAttuatori = frequenzaTopic(prendi(dati, "actuator_motors"), w0, w1);

% Vibrazioni: giroscopio grezzo con la frequenza dai pacchetti
[X, t] = spacchetta(gyr, 1 / g.fsPacchetti);
sel = t >= w0 & t <= w1;
[P, fq] = psdTotale(X(sel, :), g.fsPacchetti, cfg.nPSD);
s.fPicco = piccoInBanda(P, fq, cfg.bandaPicco);
s.fPiccoDichiarata = s.fPicco * g.fsDichiarata / g.fsPacchetti;
lim = fq <= 600;
s.f = fq(lim);
s.P = P(lim);

% Riferimento sui tempi del controllore: vehicle_angular_velocity
av = prendi(dati, "vehicle_angular_velocity");
if ~isempty(av)
    tv = tempoSample(av);
    selv = tv >= w0 & tv <= w1;
    [Pv, fv] = psdSuGriglia(tv(selv), double(av.xyz(selv, :)), 1000, 2048);
    s.fPiccoFiltrato = piccoInBanda(Pv, fv, cfg.bandaPicco);
end
end

function [w0, w1] = finestraHover(t, rpm, cfg)
% Hover stabile: il tratto continuo più lungo in cui il giro medio dei motori
% supera cfg.sogliaVolo volte il suo 95-esimo percentile. Si scartano
% cfg.margine secondi a ciascun estremo (transitori di decollo e atterraggio)
% e si tengono al massimo cfg.durataMax secondi al centro, così che i voli
% lunghi non pesino più degli altri.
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
% Giri per motore da esc_status. Le colonne riportano l'indice dell'ESC
% (es. esc[0].esc_rpm); il motore si ricava da actuator_function (101 = M1 ... 106 = M6).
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

function p = passoQuantizzazione(rpm)
% Passo minimo tra i valori di RPM registrati. Gli RPM sono interi, quindi un
% passo non intero (es. 14.29) produce differenze alterne (14 e 15): se ne
% prende la media.
v = unique(rpm(rpm > 0));
dv = diff(v);
dv = dv(dv > 0);
if isempty(dv)
    p = NaN;
    return
end
p = mean(dv(dv < 1.5 * min(dv)));
end

function r = statFifo(tt)
% Base dei tempi di un topic FIFO: campioni per pacchetto, intervallo medio
% tra pacchetti (esclusi i buchi), frequenza dichiarata e frequenza effettiva.
ts = tempoSample(tt);
ns = double(tt.samples);
r.dts = diff(ts);
normali = r.dts < 1.5 * median(r.dts);
r.campMin = min(ns);
r.campMax = max(ns);
r.intervallo = mean(r.dts(normali));
r.fsDichiarata = 1 / median(inSecondi(tt.dt));
r.fsPacchetti = mean(ns) / r.intervallo;
r.buchi = nnz(~normali);
r.pacchetti = numel(ns);
end

function [X, t] = spacchetta(tt, passo)
% Sequenza dei campioni di un topic FIFO. Ogni riga contiene fino a 32
% campioni per asse, validi i primi 'samples'; i valori interi si moltiplicano
% per la scala del proprio pacchetto. 'passo' (s) colloca i campioni dentro il
% pacchetto, assumendo che timestamp_sample sia l'istante dell'ultimo campione.
ns = double(tt.samples);
nmax = max(ns);
sc = double(tt.scale);
ts = tempoSample(tt);
P = numel(ns);
valido = (1:nmax) <= ns;
assi = {'x', 'y', 'z'};
X = zeros(nnz(valido), 3);
for k = 1:3
    M = (double(tt.(assi{k})(:, 1:nmax)) .* sc).';
    X(:, k) = M(valido.');
end
pk = repmat(1:P, nmax, 1);          pk = pk(valido.');
ii = repmat((0:nmax - 1)', 1, P);   ii = ii(valido.');
t = ts(pk) - (ns(pk) - 1 - ii) * passo;
end

function [P, f] = psdTotale(X, fs, n)
% PSD di Welch (finestra di Hann, sovrapposizione del 50%), sommata sui tre assi
X = X - mean(X, 1);
n = min(n, 2^floor(log2(size(X, 1))));
[P, f] = pwelch(X, hann(n), n / 2, n, fs);
P = sum(P, 2);
end

function [P, f] = psdSuGriglia(t, X, fsGriglia, n)
% PSD di un segnale a campionamento irregolare, interpolato su una griglia uniforme
[t, iu] = unique(t);
X = X(iu, :);
tg = (t(1):1 / fsGriglia:t(end))';
[P, f] = psdTotale(interp1(t, X, tg, 'linear'), fsGriglia, n);
end

function fp = piccoInBanda(P, f, banda)
% Frequenza del massimo della PSD dentro la banda indicata
sel = f >= banda(1) & f <= banda(2);
fb = f(sel);
[~, k] = max(P(sel));
fp = fb(k);
end

function [E, fp] = energiaBanda(P, f, banda)
% Integrale della PSD nella banda, cioè la potenza del segnale in quella banda,
% e frequenza del massimo della PSD nella stessa banda
sel = f >= banda(1) & f <= banda(2);
E = trapz(f(sel), P(sel));
fb = f(sel);
[~, k] = max(P(sel));
fp = fb(k);
end

function [e1, e2, f2, fL] = armoniche(f, P, f1, cfg)
% Energia attorno alla prima armonica f1 e alla seconda 2*f1 (semibanda relativa
% cfg.semiBanda), frequenza del massimo nella banda della 2x e picco più alto
% nella banda larga, che dice quale delle due armoniche domina
b = [1 - cfg.semiBanda, 1 + cfg.semiBanda];
e1 = energiaBanda(P, f, f1 * b);
[e2, f2] = energiaBanda(P, f, 2 * f1 * b);
fL = piccoInBanda(P, f, cfg.bandaLarga);
end

function d = decodificaDeviceId(id)
% device_id di PX4 (documentazione PX4, "Driver Development", Device ID
% Encoding). Dal bit meno significativo: tipo di bus (3 bit), numero del bus
% (5 bit), indirizzo sul bus (8 bit; con SPI è lo slot di selezione del chip) e
% tipo di dispositivo (8 bit), che identifica il modello del sensore.
if ~isfinite(id) || id <= 0
    d = "";
    return
end
tipoBus   = mod(id, 8);
bus       = mod(floor(id / 8), 32);
indirizzo = mod(floor(id / 256), 256);
tipo      = mod(floor(id / 65536), 256);
nomiBus = ["sconosciuto" "I2C" "SPI" "UAVCAN"];
if tipoBus < numel(nomiBus)
    nomeBus = nomiBus(tipoBus + 1);
else
    nomeBus = "bus di tipo " + tipoBus;
end
d = sprintf("%d = %s bus %d / indirizzo %d / devtype 0x%02X", id, nomeBus, bus, indirizzo, tipo);
end

function fs = frequenzaTopic(tt, w0, w1)
% Frequenza di registrazione di un topic nell'hover: messaggi registrati diviso
% durata. È più robusta dell'inverso dell'intervallo mediano, che con intervalli
% irregolari dipende da quale intervallo cade a metà della distribuzione.
fs = NaN;
if isempty(tt), return; end
t = seconds(tt.Properties.RowTimes);
t = t(t >= w0 & t <= w1);
if numel(t) >= 2
    fs = (numel(t) - 1) / (t(end) - t(1));
end
end

function v = valoreParametro(par, nomiPar, nome)
% Valore di un parametro del log (NaN se manca)
k = find(nomiPar == nome, 1);
v = NaN;
if ~isempty(k)
    x = par{k, 2};
    if iscell(x), x = x{1}; end
    v = double(x);
end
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
