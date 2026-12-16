%% analisi_dataset.m
% Analisi preliminare del dataset (revisione del 22/12/2026).
%
% Lo script raccoglie le verifiche fatte sul dataset e le scelte che ne derivano:
%   1. composizione del dataset e fattori di confondimento;
%   2. misure su ogni volo di hover (base dei tempi, giri dei motori, vibrazioni);
%   3. base dei tempi dei dati inerziali grezzi;
%   4. due voli di esempio: intervalli tra pacchetti, spettri, scala dell'accelerometro;
%   5. frequenza delle vibrazioni e giri dei motori;
%   6. frequenze di registrazione nelle diverse sessioni;
%   7. indicatori di sintesi.
%
% Uso: dalla cartella MP-Progetto, run('src/analisi_dataset.m').
% Ingressi: raw_data/registro_voli.csv e raw_data/<sessione>/<volo>.ulg.
% Uscite:   results/analisi_dataset/: tabelle CSV numerate per sezione, figure PNG
%           e 0_dizionario_colonne.csv, che descrive le colonne di 2_misure_per_volo.csv.
% La sezione 2 salva le misure in una cache: le esecuzioni successive ripartono
% da lì, a meno di impostare cfg.ricalcola = true.

%% 0. Impostazioni
clear; clc; close all;

percorso = mfilename('fullpath');
if isempty(percorso)
    cfg.root = pwd;                       % esecuzione per sezioni: cartella corrente = MP-Progetto
else
    cfg.root = fileparts(fileparts(percorso));
end
cfg.dati       = fullfile(cfg.root, 'raw_data');
cfg.risultati  = fullfile(cfg.root, 'results', 'analisi_dataset');
cfg.uso        = "nucleo_hover";          % voli su cui si sviluppa il metodo
cfg.esempi     = ["2026-05-27" "13_56_40.ulg";     % pale sane
                  "2026-05-27" "16_07_29.ulg"];    % pala di M1 danneggiata al 10%
cfg.sogliaVolo = 0.7;       % hover: giro medio dei motori sopra il 70% del 95-esimo percentile
cfg.margine    = 5;         % s scartati dopo il decollo e prima dell'atterraggio
cfg.durataMax  = 60;        % s analizzati al massimo per volo, al centro dell'hover
cfg.nPSD       = 2^14;      % campioni per segmento della PSD dei FIFO (circa 2 s, risoluzione 0.5 Hz)
cfg.bandaPicco = [60 160];  % Hz, banda in cui cercare la vibrazione dei rotori
cfg.ricalcola  = false;

if ~isfolder(cfg.risultati), mkdir(cfg.risultati); end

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
    conf.vento_kmh(k) = strjoin(unique(hov.vento_kmh(r)), ", ");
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
% si misurano: base dei tempi dei FIFO, scala dell'accelerometro, giri dei
% motori, frequenza dominante delle vibrazioni (sul giroscopio grezzo e sulla
% velocità angolare elaborata da PX4), frequenze di registrazione dei topic
% principali. I dettagli sono nelle funzioni locali in fondo al file.

fprintf('\n=== 2. Misure su ogni volo ===\n');
chiavi = hov.sessione + "/" + hov.file;
fileCache = fullfile(cfg.risultati, 'cache_voli.mat');
usaCache = false;
if isfile(fileCache) && ~cfg.ricalcola
    c = load(fileCache, 'V', 'chiaviCache');
    usaCache = isequal(c.chiaviCache, chiavi);
end
if usaCache
    V = c.V;
    fprintf('Misure lette dalla cache (%d voli).\n', numel(V));
else
    V = repmat(voloVuoto(), height(hov), 1);
    for i = 1:height(hov)
        fprintf('[%2d/%d] %s ... ', i, height(hov), chiavi(i));
        try
            V(i) = analizzaVolo(fullfile(cfg.dati, hov.sessione(i), hov.file(i)), cfg);
            fprintf('ok\n');
        catch err
            V(i).errore = string(err.message);
            fprintf('errore: %s\n', err.message);
        end
    end
    chiaviCache = chiavi;
    save(fileCache, 'V', 'chiaviCache');
end

voli = [hov(:, {'sessione', 'file', 'classe_pct', 'motore_danneggiato'}), ...
        struct2table(rmfield(V, {'f', 'P'}))];

% Frequenza di riferimento dei rotori: media dei sei motori per i voli sani,
% motore danneggiato per gli altri (lo sbilanciamento vibra alla sua rotazione).
rpm = vertcat(V.rpm);
voli.f_rif = mean(rpm, 2, 'omitnan') / 60;
dan = find(hov.danneggiato & ~isnan(hov.motore));
voli.f_rif(dan) = rpm(sub2ind(size(rpm), dan, hov.motore(dan))) / 60;
voli.rapporto_picco_rif = voli.fPicco ./ voli.f_rif;

ok = voli.errore == "";
if any(~ok)
    fprintf('Voli con errori:\n');
    disp(voli(~ok, {'sessione', 'file', 'errore'}));
end
writetable(voli, fullfile(cfg.risultati, '2_misure_per_volo.csv'));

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
    'rawRateGyroPx4',       'Hz',       'gyro_raw_rate_hz di vehicle_imu_status, mediana nell''hover'
    'rawRateAccPx4',        'Hz',       'accel_raw_rate_hz di vehicle_imu_status, mediana nell''hover'
    'fsCombined',           'Hz',       'frequenza di registrazione di sensor_combined'
    'fsAttitude',           'Hz',       'frequenza di registrazione di vehicle_attitude'
    'fsEsc',                'Hz',       'frequenza di registrazione di esc_status'
    'fsAttuatori',          'Hz',       'frequenza di registrazione di actuator_motors'
    'fPicco',               'Hz',       'picco del giroscopio FIFO tra 60 e 160 Hz, con la frequenza dai pacchetti'
    'fPiccoDichiarata',     'Hz',       'lo stesso picco, calcolato con la frequenza dichiarata'
    'fPiccoFiltrato',       'Hz',       'picco di vehicle_angular_velocity (tempi del controllore) tra 60 e 160 Hz'
    'f_rif',                'Hz',       'RPM/60 di riferimento: media dei sei motori (sani) o motore danneggiato'
    'rapporto_picco_rif',   '-',        'fPicco / f_rif'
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
    strjoin(string(unique(round(w.fsDichiarata, 1))), ", "));
fprintf('Frequenza dai pacchetti, giroscopio: mediana %.1f Hz, da %.1f a %.1f Hz\n', ...
    fsPac, min(w.fsPacchetti), max(w.fsPacchetti));
fprintf('Rapporto dichiarata / pacchetti: %.4f\n', fsDich / fsPac);
fprintf('Campioni per pacchetto: giroscopio da %d a %d, accelerometro da %d a %d\n', ...
    min(w.campMinGyro), max(w.campMaxGyro), min(w.campMinAcc), max(w.campMaxAcc));
fprintf('Pacchetti mancanti: giroscopio %.3f%%, accelerometro %.2f%% (media sui voli)\n', ...
    100 * mean(w.buchiGyro ./ w.pacchettiGyro), 100 * mean(w.buchiAcc ./ w.pacchettiAcc));
rB = w.fPicco ./ w.fPiccoFiltrato;
rA = w.fPiccoDichiarata ./ w.fPiccoFiltrato;
fprintf('Picco FIFO / picco di vehicle_angular_velocity:\n');
fprintf('   con la frequenza dai pacchetti: mediana %.3f (da %.3f a %.3f)\n', median(rB, 'omitnan'), min(rB), max(rB));
fprintf('   con la frequenza dichiarata:    mediana %.3f (da %.3f a %.3f)\n', median(rA, 'omitnan'), min(rA), max(rA));
fprintf('Frequenze stimate da PX4 (vehicle_imu_status): giroscopio %.0f Hz, accelerometro %.0f Hz\n', ...
    median(w.rawRateGyroPx4, 'omitnan'), median(w.rawRateAccPx4, 'omitnan'));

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
% Una pala danneggiata sbilancia il rotore: la forza dello sbilanciamento ruota
% con l'elica e produce una vibrazione alla frequenza di rotazione del motore,
% RPM/60 (macchine rotanti: slide 08, p. 41; sbobine p. 57). Se il picco
% dominante segue i giri dei motori da un volo all'altro, la sua origine è nei
% rotori; il rapporto tra picco e RPM/60 dice se i giri registrati sono in scala.
% PX4 ricava gli RPM dai giri elettrici (eRPM) dividendo per il numero di coppie
% polari impostato: il passo con cui variano gli RPM registrati lo rivela, se
% gli ESC trasmettono gli eRPM in unità da 100 (ipotesi sul protocollo).

fprintf('\n=== 5. Vibrazioni e giri dei motori ===\n');
colori = [0 0.447 0.741; 0.929 0.694 0.125; 0.85 0.325 0.098];
classi = [0 5 10];
nomiClassi = ["pale sane" "pala al 5%" "pala al 10%"];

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
fprintf('Parametri sui poli nel log: %s\n', strjoin(unique(voli.poliParametro(ok)), " | "));

fig = nuovaFigura(800, 600);
marcatori = 'osd^v';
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

%% 6. Frequenze di registrazione nelle diverse sessioni
% Se la frequenza con cui un topic è registrato cambia da una sessione all'altra,
% ogni feature che ne dipende porta con sé l'impronta della sessione.

fprintf('\n=== 6. Frequenze di registrazione per sessione ===\n');
freq = groupsummary(voli(ok, :), 'sessione', 'median', ...
    {'fsCombined', 'fsAttitude', 'fsAttuatori', 'fsEsc', 'fsPacchetti'});
disp(freq);
writetable(freq, fullfile(cfg.risultati, '6_frequenze_per_sessione.csv'));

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
    'base_tempi',    'pacchetti_mancanti_gyro',       quotaGyro,          '%',    'pacchetti del giroscopio mancanti, media sui voli'
    'base_tempi',    'pacchetti_mancanti_acc',        quotaAcc,           '%',    'pacchetti dell''accelerometro mancanti, media sui voli'
    'base_tempi',    'picco_su_riferimento_pacchetti', median(rB, 'omitnan'), '-', 'picco FIFO (frequenza dai pacchetti) / picco di vehicle_angular_velocity, mediana'
    'base_tempi',    'picco_su_riferimento_dichiarata', median(rA, 'omitnan'), '-', 'picco FIFO (frequenza dichiarata) / picco di vehicle_angular_velocity, mediana'
    'base_tempi',    'fs_px4_gyro',                   median(w.rawRateGyroPx4, 'omitnan'), 'Hz', 'gyro_raw_rate_hz di vehicle_imu_status, mediana'
    'base_tempi',    'fs_px4_acc',                    median(w.rawRateAccPx4, 'omitnan'),  'Hz', 'accel_raw_rate_hz di vehicle_imu_status, mediana'
    'scala_acc',     'quota_scala_ampia',             100 * median(w.quotaScalaGrossa, 'omitnan'), '%', 'pacchetti dell''accelerometro con fondo scala ampio durante l''hover, mediana'
    'rotori',        'rapporto_picco_rpm',            kTutti,             '-',    'pendenza della retta per l''origine picco = k * RPM/60, tutti i voli'
    'rotori',        'rapporto_picco_rpm_sani',       kSani,              '-',    'come sopra, solo voli sani (RPM/60 medio dei sei motori)'
    'rotori',        'rapporto_picco_rpm_danneggiati', kDann,             '-',    'come sopra, solo voli danneggiati (RPM/60 del motore danneggiato)'
    'rotori',        'correlazione_picco_rpm',        rho,                '-',    'correlazione di Pearson tra picco e RPM/60'
    'rotori',        'passo_rpm',                     passo,              'RPM',  'passo con cui variano gli RPM registrati, mediana sui voli'
    'rotori',        'coppie_polari_px4',             coppieImpostate,    '-',    'coppie polari usate da PX4, se gli eRPM arrivano in unità da 100 (ipotesi)'
    'rotori',        'coppie_polari_compatibili',     coppieImpostate / kTutti, '-', 'coppie polari che porterebbero il rapporto picco/RPM a 1'
    'registrazione', 'fs_sensor_combined_min',        min(freq.median_fsCombined), 'Hz', 'frequenza mediana di sensor_combined, sessione più lenta'
    'registrazione', 'fs_sensor_combined_max',        max(freq.median_fsCombined), 'Hz', 'frequenza mediana di sensor_combined, sessione più veloce'
    'registrazione', 'fs_vehicle_attitude_min',       min(freq.median_fsAttitude), 'Hz', 'frequenza mediana di vehicle_attitude, sessione più lenta'
    'registrazione', 'fs_vehicle_attitude_max',       max(freq.median_fsAttitude), 'Hz', 'frequenza mediana di vehicle_attitude, sessione più veloce'
    'registrazione', 'fs_esc_min',                    min(freq.median_fsEsc),      'Hz', 'frequenza mediana di esc_status, sessione più lenta'
    'registrazione', 'fs_esc_max',                    max(freq.median_fsEsc),      'Hz', 'frequenza mediana di esc_status, sessione più veloce'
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
    'campMinGyro', NaN, 'campMaxGyro', NaN, 'intervalloGyro', NaN, 'fsDichiarata', NaN, ...
    'fsPacchetti', NaN, 'buchiGyro', NaN, 'pacchettiGyro', NaN, ...
    'campMinAcc', NaN, 'campMaxAcc', NaN, 'fsPacchettiAcc', NaN, 'buchiAcc', NaN, 'pacchettiAcc', NaN, ...
    'quotaScalaGrossa', NaN, 'rawRateGyroPx4', NaN, 'rawRateAccPx4', NaN, ...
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
             "vehicle_angular_velocity" "sensor_combined" "vehicle_attitude" "actuator_motors"];
try
    richiesti = richiesti(ismember(richiesti, string(u.AvailableTopics.TopicNames)));
catch
end
dati = readTopicMsgs(u, 'TopicNames', cellstr(richiesti));

par = readParameters(u);
nomiPar = string(par{:, 1});
selPol = (startsWith(nomiPar, "DSHOT") | startsWith(nomiPar, "MOT")) & contains(nomiPar, "POL");
s.poliParametro = strjoin(nomiPar(selPol) + "=" + string(par{selPol, 2}), " ");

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

% Frequenze stimate da PX4
st = prendi(dati, "vehicle_imu_status");
if ~isempty(st)
    tst = seconds(st.Properties.RowTimes);
    inW = tst >= w0 & tst <= w1;
    s.rawRateGyroPx4 = median(double(st.gyro_raw_rate_hz(inW)));
    s.rawRateAccPx4  = median(double(st.accel_raw_rate_hz(inW)));
end

% Frequenze di registrazione
s.fsCombined  = frequenzaTopic(prendi(dati, "sensor_combined"));
s.fsAttitude  = frequenzaTopic(prendi(dati, "vehicle_attitude"));
s.fsEsc       = frequenzaTopic(esc);
s.fsAttuatori = frequenzaTopic(prendi(dati, "actuator_motors"));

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

function fs = frequenzaTopic(tt)
% Frequenza di registrazione di un topic: inverso dell'intervallo mediano
if isempty(tt)
    fs = NaN;
else
    fs = 1 / median(diff(seconds(tt.Properties.RowTimes)));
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
