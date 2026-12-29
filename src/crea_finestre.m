%% crea_finestre.m
% Dal datalog uniformato alle finestre di hover (revisione del 4/01/2027).
%
% Lo script divide il tratto di volo in finestre della stessa durata, senza
% dati mancanti: su ogni finestra si calcoleranno poi le feature. Sezioni:
%   1. voli e tratti di hover uniformati;
%   2. geometria e verso di rotazione dei motori, letti dai parametri del log;
%   3. scelta della durata delle finestre;
%   4. taglio delle finestre e tabella per il Diagnostic Feature Designer;
%   5. controlli: finestre per volo e per classe, due voli di esempio;
%   6. indicatori di sintesi.
%
% Uso: dalla cartella del progetto (uav-propeller-fault-detection),
%      run('src/crea_finestre.m'), dopo uniforma_datalog.m.
% Ingressi: raw_data/registro_voli.csv, processed_data/uniforma_datalog/*.mat e,
%           solo per i parametri, raw_data/<sessione>/<volo>.ulg.
% Uscite:   processed_data/crea_finestre/finestre.mat, con la tabella 'finestre'
%           (una riga per finestra). Non è versionato: si rigenera con questo script.
%           results/crea_finestre/: tabelle CSV numerate per sezione, figure PNG
%           e 0_dizionario_colonne.csv.
% I parametri letti dai log restano in cache/crea_finestre.mat; per rileggerli:
% cfg.ricalcola = true.

%% 0. Impostazioni
clear; clc; close all;

percorso = mfilename('fullpath');
if isempty(percorso)
    cfg.root = pwd;                       % esecuzione per sezioni: cartella corrente = cartella del progetto
else
    cfg.root = fileparts(fileparts(percorso));
end
cfg.dati      = fullfile(cfg.root, 'raw_data');
cfg.ingresso  = fullfile(cfg.root, 'processed_data', 'uniforma_datalog');
cfg.uscita    = fullfile(cfg.root, 'processed_data', 'crea_finestre');
cfg.risultati = fullfile(cfg.root, 'results', 'crea_finestre');
cfg.cache     = fullfile(cfg.root, 'cache');
cfg.uso       = ["nucleo_hover" "hover_payload" "traiettoria"];   % stessi voli di uniforma_datalog.m
cfg.tipi      = ["hover" "payload" "traiettoria"];                % nomi brevi, nello stesso ordine
cfg.esempi    = ["2026-05-27" "13_56_40.ulg";     % pale sane
                 "2026-05-27" "16_07_29.ulg"];    % pala di M1 danneggiata al 10%
cfg.sessioneMista = "2026-05-27";        % sessione con più voli sani e danneggiati insieme (7 e 7)
cfg.fs          = 1000;     % Hz, frequenza della griglia comune
cfg.durata      = 3;        % s, durata delle finestre (motivazione nella sezione 3)
cfg.durateProva = [1 2 3 5];   % s, durate messe a confronto
cfg.liscio      = 0.2;      % s, media mobile sui giri medi: toglie il rumore delle singole letture degli ESC
cfg.versioneUniforma = 3;   % versione minima di uniforma_datalog.m con cui sono stati prodotti i .mat
cfg.ricalcola   = false;
assert(ismember(cfg.durata, cfg.durateProva), 'cfg.durata deve essere una delle durate in cfg.durateProva.');

if ~isfolder(cfg.uscita), mkdir(cfg.uscita); end
if ~isfolder(cfg.risultati), mkdir(cfg.risultati); end
if ~isfolder(cfg.cache), mkdir(cfg.cache); end

%% 1. Voli e tratti di hover uniformati
% Di ogni volo si tiene solo la finestra di hover trovata da uniforma_datalog.m.
% Un istante è valido se ci sono tutti i segnali che serviranno alle feature:
% giroscopio, accelerometro, giri e comandi dei sei motori. Le interruzioni del
% log e i tratti accanto ai buchi sono NaN, quindi non validi.
% Negli hover (con o senza payload) il drone sta fermo in quota; nelle
% traiettorie la finestra è la parte centrale del volo, con il drone che si muove.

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
nomeVolo = hov.sessione + "_" + erase(hov.file, ".ulg");
manca = ~isfile(fullfile(cfg.ingresso, nomeVolo + ".mat"));
if any(manca & hov.uso_proposto == cfg.uso(1))
    error('Mancano dei voli di hover uniformati: eseguire prima uniforma_datalog.m.');
elseif any(manca)
    warning('Voli esclusi perché non uniformati: %s', strjoin(nomeVolo(manca)', ", "));
    hov(manca, :) = [];
    nomeVolo(manca) = [];
end
nV = height(hov);
[~, k] = ismember(hov.uso_proposto, cfg.uso);
tipo = cfg.tipi(k)';
hover = tipo == "hover";
etichette = cellstr(hov.sessione + " " + erase(hov.file, ".ulg"));
sano = hov.classe_pct == 0;

segnali = ["gyr_" + ["x" "y" "z"], "acc_" + ["x" "y" "z"], "rpm_M" + (1:6), "cmd_M" + (1:6)];
colGyr = 1:3;
colAcc = 4:6;
colRpm = 7:12;
colMot = 7:18;                            % giri e comandi

fprintf('\n=== 1. Voli e tratti di hover ===\n');
tratti = cell(nV, 1);
for i = 1:nV
    fileMat = fullfile(cfg.ingresso, nomeVolo(i) + ".mat");
    c = load(fileMat, 'dati', 'info');
    if c.info.parametri(1) < cfg.versioneUniforma
        error('%s viene da una versione vecchia di uniforma_datalog.m: rieseguirlo.', fileMat);
    end
    t = seconds(c.dati.Time);
    inH = t >= c.info.inizioHover & t <= c.info.fineHover;
    h = struct();
    h.t = t(inH);
    h.X = c.dati{inH, cellstr(segnali)};
    h.riempAcc = c.dati.acc_riempito(inH);
    h.valido = all(isfinite(h.X), 2);
    h.giri = movmean(mean(h.X(:, colRpm), 2), round(cfg.liscio * cfg.fs), 'omitnan') / 60;   % giri medi dei sei motori [Hz]
    tratti{i} = h;
end
clear c t inH h
durataHover = cellfun(@(h) numel(h.t) / cfg.fs, tratti);
nonValidi = cellfun(@(h) 100 * mean(~h.valido), tratti);
for v = cfg.tipi
    fprintf('Voli di tipo %s: %d (%d sani, %d danneggiati)\n', v, nnz(tipo == v), nnz(tipo == v & sano), nnz(tipo == v & ~sano));
end
fprintf('Tratto di volo: da %.1f a %.1f s; istanti non validi: mediana %.2f%%, massimo %.2f%%\n', ...
    min(durataHover), max(durataHover), median(nonValidi), max(nonValidi));

%% 2. Geometria e verso di rotazione dei motori
% Perché serve. Metà dei rotori gira in senso orario e metà in senso antiorario,
% così le coppie di reazione si compensano. Se il controllo deve bilanciare una
% coppia di imbardata costante, un gruppo gira sempre più veloce dell'altro:
% confrontare un motore con la media di tutti e sei scambierebbe questa
% differenza per un effetto del danno. Prima di costruire feature di asimmetria
% bisogna quindi sapere a quale gruppo appartiene ogni motore.
%
% Il verso è nel segno di CA_ROTORn_KM (documentazione dei parametri di PX4:
% positivo = antiorario, negativo = orario); la posizione è in CA_ROTORn_PX (in
% avanti) e CA_ROTORn_PY (a destra). In PX4 i rotori si contano da 0: CA_ROTOR0
% è M1. Sono i valori impostati nel controllore: la prova sui dati è il confronto
% tra i giri dei due gruppi, volo per volo.

fprintf('\n=== 2. Geometria e verso di rotazione dei motori ===\n');
chiavi = hov.sessione + "/" + hov.file;
fileCache = fullfile(cfg.cache, 'crea_finestre.mat');
geo = [];
if isfile(fileCache) && ~cfg.ricalcola
    c = load(fileCache);
    if isfield(c, 'chiavi') && isfield(c, 'geo') && isequal(c.chiavi, chiavi)
        geo = c.geo;
        fprintf('Parametri letti dalla cache.\n');
    end
end
if isempty(geo)
    geo = struct('x', NaN(nV, 6), 'y', NaN(nV, 6), 'km', NaN(nV, 6));
    for i = 1:nV
        fprintf('[%2d/%d] parametri di %s\n', i, nV, chiavi(i));
        par = readParameters(ulogreader(fullfile(cfg.dati, hov.sessione(i), hov.file(i))));
        nomiPar = string(par{:, 1});
        for m = 1:6
            rotore = "CA_ROTOR" + (m - 1);
            geo.x(i, m)  = valoreParametro(par, nomiPar, rotore + "_PX");
            geo.y(i, m)  = valoreParametro(par, nomiPar, rotore + "_PY");
            geo.km(i, m) = valoreParametro(par, nomiPar, rotore + "_KM");
        end
    end
    save(fileCache, 'geo', 'chiavi');
end

tutti = round([geo.x geo.y geo.km], 4);
geometriaCostante = isequaln(tutti, repmat(tutti(1, :), nV, 1));
if ~geometriaCostante
    warning('La geometria dei motori cambia tra i voli: la tabella riporta solo quella del primo.');
end
km = geo.km(1, :);
if any(isnan(km))
    warning('CA_ROTORn_KM non è registrato per tutti i motori: verso non disponibile (n.d.).');
end
verso = repmat("n.d.", 6, 1);
verso(km > 0) = "antiorario";
verso(km < 0) = "orario";
geometria = table(compose("M%d", (1:6)'), geo.x(1, :)', geo.y(1, :)', ...
    mod(atan2d(geo.y(1, :)', geo.x(1, :)'), 360), km', verso, ...
    'VariableNames', {'motore', 'x', 'y', 'angolo_deg', 'km', 'verso'});
disp(geometria);
fprintf('Stessa geometria in tutti i voli: %s\n', siNo(geometriaCostante));
writetable(geometria, fullfile(cfg.risultati, '2_geometria_motori.csv'));

giriMotori = cell2mat(cellfun(@(h) median(h.X(:, colRpm), 1, 'omitnan'), tratti, 'UniformOutput', false));
giriAnti  = mean(giriMotori(:, km > 0), 2);
giriOrari = mean(giriMotori(:, km < 0), 2);
diffVerso = giriAnti - giriOrari;
giri = [hov(:, {'sessione', 'file'}), table(tipo), hov(:, {'classe_pct', 'motore_danneggiato'}), ...
        array2table(giriMotori, 'VariableNames', compose('rpm_M%d', 1:6)), ...
        table(giriAnti, giriOrari, diffVerso)];
writetable(giri, fullfile(cfg.risultati, '2_giri_per_volo.csv'));
fprintf('Antiorari più veloci degli orari in %d voli su %d; differenza: mediana %.0f RPM, da %.0f a %.0f\n', ...
    nnz(diffVerso > 0), nV, median(diffVerso), min(diffVerso), max(diffVerso));

fig = nuovaFigura(1400, 480);
plot(1:nV, giriAnti, '^', 'LineWidth', 1.2, 'DisplayName', "antiorari: " + strjoin(geometria.motore(km > 0)', ", "));
hold on; grid on;
plot(1:nV, giriOrari, 'v', 'LineWidth', 1.2, 'DisplayName', "orari: " + strjoin(geometria.motore(km < 0)', ", "));
xlim([0 nV + 1]);
set(gca, 'XTick', 1:nV, 'XTickLabel', etichette, 'XTickLabelRotation', 60, 'TickLabelInterpreter', 'none');
ylabel('giri medi del gruppo [RPM]');
legend('Location', 'best');
title('Giri dei motori in volo, per verso di rotazione');
salvaFigura(fig, cfg, '2_giri_per_verso');

%% 3. Scelta della durata delle finestre
% Una finestra lunga distingue frequenze più vicine: la risoluzione di uno
% spettro calcolato su T secondi è circa 1/T. Ma allungarla ha due costi:
%   - a ogni interruzione del log si perde il pezzo di hover che non basta a
%     completare una finestra, quindi restano meno finestre;
%   - i giri dei motori cambiano di continuo, perché il pilota e il controllo
%     correggono la quota. Se durante la finestra la frequenza di rotazione si
%     sposta di D Hz, la riga della vibrazione si allarga di circa D Hz: quando
%     D supera 1/T, una finestra più lunga non rende lo spettro più preciso.
% D si misura come escursione dei giri medi dei sei motori nella finestra, dal
% 5° al 95° percentile, dopo una media mobile di cfg.liscio secondi.
%
% Le finestre si affiancano senza sovrapporsi. Finestre sovrapposte
% condividerebbero parte dei campioni: sembrerebbero più esempi senza portare
% informazione nuova, perché la validazione si fa comunque per volo.
%
% La durata si sceglie sui voli di hover; gli altri si tagliano allo stesso modo.

fprintf('\n=== 3. Scelta della durata ===\n');
nD = numel(cfg.durateProva);
nFin = zeros(nV, nD);
usato = zeros(nV, nD);
escursione = cell(nV, nD);
for i = 1:nV
    h = tratti{i};
    for d = 1:nD
        n = round(cfg.durateProva(d) * cfg.fs);
        ini = iniziFinestre(h.valido, n);
        nFin(i, d) = numel(ini);
        usato(i, d) = 100 * numel(ini) * n / numel(h.valido);
        escursione{i, d} = escursioneGiri(h.giri, ini, n);
    end
end
durate = table(cfg.durateProva', sum(nFin(hover, :), 1)', median(nFin(hover, :), 1)', min(nFin(hover, :), [], 1)', ...
    median(usato(hover, :), 1)', min(usato(hover, :), [], 1)', 1 ./ cfg.durateProva', NaN(nD, 1), NaN(nD, 1), ...
    'VariableNames', {'durata', 'finestreTotali', 'finestreMediana', 'finestreMin', ...
                      'usatoMediana', 'usatoMin', 'risoluzione', 'escursioneMediana', 'escursione90'});
for d = 1:nD
    e = vertcat(escursione{hover, d});
    durate.escursioneMediana(d) = median(e);
    durate.escursione90(d) = prctile(e, 90);
end
disp(durate);
writetable(durate, fullfile(cfg.risultati, '3_durate.csv'));
durateVolo = [hov(:, {'sessione', 'file'}), table(tipo), hov(:, 'classe_pct'), table(durataHover, nonValidi), ...
              array2table(nFin, 'VariableNames', compose('finestre_%gs', cfg.durateProva))];
writetable(durateVolo, fullfile(cfg.risultati, '3_durate_per_volo.csv'));

fig = nuovaFigura(1100, 440);
tl = tiledlayout(fig, 1, 2, 'TileSpacing', 'compact');
ax = nexttile(tl);
plot(ax, durate.durata, durate.usatoMediana, 'o-', 'LineWidth', 1.2, 'DisplayName', 'mediana sui voli');
hold(ax, 'on'); grid(ax, 'on');
plot(ax, durate.durata, durate.usatoMin, 's--', 'LineWidth', 1.2, 'DisplayName', 'volo peggiore');
xl = xline(ax, cfg.durata, ':', 'LineWidth', 1.2);
xl.DisplayName = sprintf('durata scelta (%g s)', cfg.durata);
xlabel(ax, 'durata della finestra [s]'); ylabel(ax, 'hover coperto dalle finestre [%]');
legend(ax, 'Location', 'southwest');
title(ax, 'Quanto hover si perde');
ax = nexttile(tl);
plot(ax, durate.durata, durate.risoluzione, 'o-', 'LineWidth', 1.2, 'DisplayName', 'risoluzione 1/T');
hold(ax, 'on'); grid(ax, 'on');
plot(ax, durate.durata, durate.escursioneMediana, 's-', 'LineWidth', 1.2, 'DisplayName', 'escursione dei giri (mediana)');
plot(ax, durate.durata, durate.escursione90, 's--', 'LineWidth', 1.2, 'DisplayName', 'escursione dei giri (90° percentile)');
xl = xline(ax, cfg.durata, ':', 'LineWidth', 1.2);
xl.HandleVisibility = 'off';
xlabel(ax, 'durata della finestra [s]'); ylabel(ax, 'frequenza [Hz]');
legend(ax, 'Location', 'northwest');
title(ax, 'Risoluzione e variazione dei giri');
salvaFigura(fig, cfg, '3_scelta_durata');

%% 4. Taglio delle finestre e tabella per il Diagnostic Feature Designer
% Il Diagnostic Feature Designer lavora su un ensemble: una tabella in cui ogni
% riga è un membro (qui una finestra) e le colonne sono di due tipi:
%   - segnali: timetable con l'asse dei tempi della finestra, che parte da 0;
%   - variabili di condizione: descrivono il membro (classe, danno, motore,
%     sessione, volo, tipo di volo). Sono di tipo categorical, che l'app riconosce da sola
%     come condizioni; un numero verrebbe preso per una feature.
% Volo e sessione servono alla validazione, non come ingressi del modello. La
% coppia volo + finestra identifica la riga e la lega a 4_finestre.csv.

fprintf('\n=== 4. Taglio delle finestre di %g s ===\n', cfg.durata);
n = round(cfg.durata * cfg.fs);
blocchi = cell(nV, 1);
elenco = cell(nV, 1);
nPerVolo = zeros(nV, 1);
for i = 1:nV
    h = tratti{i};
    ini = iniziFinestre(h.valido, n);
    nf = numel(ini);
    nPerVolo(i) = nf;
    if nf == 0
        warning('Nessuna finestra completa in %s.', nomeVolo(i));
        continue
    end
    G = cell(nf, 1);  A = cell(nf, 1);  M = cell(nf, 1);
    giriMedi = zeros(nf, 1);
    riempitiAcc = zeros(nf, 1);
    for k = 1:nf
        r = ini(k):ini(k) + n - 1;
        G{k} = segnaleFinestra(h.X(r, colGyr), segnali(colGyr), cfg.fs);
        A{k} = segnaleFinestra(h.X(r, colAcc), segnali(colAcc), cfg.fs);
        M{k} = segnaleFinestra(h.X(r, colMot), segnali(colMot), cfg.fs);
        giriMedi(k) = 60 * mean(h.giri(r));
        riempitiAcc(k) = 100 * mean(h.riempAcc(r));
    end
    if sano(i)
        classe = "sana";
        motore = "nessuno";
    else
        classe = "danneggiata";
        motore = hov.motore_danneggiato(i);
    end
    cond = table(compose("%02d", (1:nf)'), repmat(nomeVolo(i), nf, 1), repmat(hov.sessione(i), nf, 1), ...
        repmat(tipo(i), nf, 1), repmat(classe, nf, 1), repmat(hov.classe_pct(i) + "%", nf, 1), repmat(motore, nf, 1), ...
        'VariableNames', {'finestra', 'volo', 'sessione', 'tipo', 'classe', 'danno', 'motore'});
    blocchi{i} = [cond, table(G, A, M, 'VariableNames', {'giroscopio', 'accelerometro', 'motori'})];
    elenco{i} = [cond, table(h.t(ini), h.t(ini) - h.t(1), giriMedi, escursioneGiri(h.giri, ini, n), riempitiAcc, ...
        'VariableNames', {'tInizio', 'tInizioHover', 'giriMedi', 'escursioneGiri', 'riempitiAcc'})];
end
finestre = vertcat(blocchi{:});
elenco = vertcat(elenco{:});
clear blocchi G A M cond
finestre.classe = categorical(finestre.classe, ["sana" "danneggiata"]);
finestre.danno = categorical(finestre.danno, ["0%" "5%" "10%"]);
finestre.tipo = categorical(finestre.tipo, cfg.tipi);
for v = ["finestra" "volo" "sessione" "motore"]
    finestre.(v) = categorical(finestre.(v));
end

% Controllo: tutte le finestre complete e della stessa lunghezza
for v = ["giroscopio" "accelerometro" "motori"]
    complete = cellfun(@(tt) height(tt) == n && all(isfinite(tt.Variables), 'all'), finestre.(v));
    assert(all(complete), 'Finestre incomplete nella colonna %s.', v);
end
fprintf('Finestre: %d (%d sane, %d danneggiate), %d campioni ciascuna, tutte complete.\n', ...
    height(finestre), nnz(finestre.classe == "sana"), nnz(finestre.classe == "danneggiata"), n);
disp(groupcounts(finestre, {'sessione', 'tipo', 'danno'}));
writetable(elenco, fullfile(cfg.risultati, '4_finestre.csv'));
fileUscita = fullfile(cfg.uscita, 'finestre.mat');
save(fileUscita, 'finestre');
fprintf('Tabella per il Diagnostic Feature Designer: %s\n', fileUscita);

%% 5. Controlli
% Il numero di finestre dipende dalle interruzioni del log, che non hanno a che
% fare con le pale. Se però i voli sani ne avessero sempre più dei danneggiati,
% il numero rivelerebbe la classe. Si misura con l'AUC: la probabilità che un
% volo sano preso a caso abbia più finestre di uno danneggiato (a parità vale
% 1/2). 0.5 = il numero non dice nulla sulla classe, 0 o 1 = la rivela del tutto.
% Il classificatore vedrà le finestre una per una e mai il loro numero, ma un
% volo con più finestre peserebbe di più nell'addestramento: si compensa dando a
% ogni finestra peso 1 / (finestre del suo volo).

fprintf('\n=== 5. Controlli ===\n');
mista = hov.sessione == cfg.sessioneMista;       % il 27/05 sono tutti hover
aucTutti = aucConteggi(nPerVolo(sano), nPerVolo(~sano));
aucMista = aucConteggi(nPerVolo(sano & mista), nPerVolo(~sano & mista));
fprintf('Finestre per volo: sani mediana %g (da %d a %d), danneggiati mediana %g (da %d a %d)\n', ...
    median(nPerVolo(sano)), min(nPerVolo(sano)), max(nPerVolo(sano)), ...
    median(nPerVolo(~sano)), min(nPerVolo(~sano)), max(nPerVolo(~sano)));
fprintf('AUC del numero di finestre (0.5 = non distingue le classi): %.2f su tutti i voli, %.2f nella sessione %s\n', ...
    aucTutti, aucMista, cfg.sessioneMista);

fig = nuovaFigura(1400, 480);
x = (1:nV)';
bar(x(sano), nPerVolo(sano), 'DisplayName', 'pale sane');
hold on; grid on;
bar(x(~sano), nPerVolo(~sano), 'DisplayName', 'pala danneggiata');
yl = yline(floor(max(durataHover) / cfg.durata), ':', 'LineWidth', 1.2);
yl.DisplayName = 'massimo possibile in 60 s';
set(gca, 'XTick', x, 'XTickLabel', etichette, 'XTickLabelRotation', 60, 'TickLabelInterpreter', 'none');
ylabel('finestre complete');
legend('Location', 'eastoutside');
title(sprintf('Finestre complete di %g s per volo', cfg.durata));
salvaFigura(fig, cfg, '5_finestre_per_volo');

% Due voli di esempio: giri medi nell'hover, interruzioni e finestre
fig = nuovaFigura(1200, 640);
tl = tiledlayout(fig, size(cfg.esempi, 1), 1, 'TileSpacing', 'compact');
for e = 1:size(cfg.esempi, 1)
    ax = nexttile(tl);
    i = find(hov.sessione == cfg.esempi(e, 1) & hov.file == cfg.esempi(e, 2), 1);
    if isempty(i), continue; end
    h = tratti{i};
    ts = h.t - h.t(1);
    ini = iniziFinestre(h.valido, n);
    hold(ax, 'on'); grid(ax, 'on');
    for k = 1:numel(ini)                  % due toni alternati: si vede dove finisce una finestra
        rg = xregion(ax, ts(ini(k)), ts(ini(k) + n - 1), 'FaceAlpha', 0.10 + 0.12 * mod(k, 2));
        rg.HandleVisibility = 'off';
    end
    g = 60 * h.giri;
    g(~h.valido) = NaN;                   % la linea si interrompe dove mancano i dati
    plot(ax, ts, g, 'LineWidth', 1.2);
    xlim(ax, [0 ts(end)]);
    ylabel(ax, 'giri medi [RPM]');
    if sano(i)
        descr = "pale sane";
    else
        descr = "pala di " + hov.motore_danneggiato(i) + " al " + hov.classe_pct(i) + "%";
    end
    title(ax, sprintf('%s, %s', chiavi(i), descr), 'Interpreter', 'none');
    subtitle(ax, sprintf('%d finestre di %g s (fasce); istanti non validi: %.2f%%', numel(ini), cfg.durata, nonValidi(i)));
end
xlabel(ax, 'tempo dall''inizio dell''hover [s]');
salvaFigura(fig, cfg, '5_esempi_finestre');

%% 6. Indicatori di sintesi

fprintf('\n=== 6. Indicatori di sintesi ===\n');
r = durate.durata == cfg.durata;
inHover = finestre.tipo == "hover";
ind = {
    'motori',   'geometria_costante',        double(geometriaCostante), '-',   '1 se posizioni e versi dei motori sono uguali in tutti i log'
    'motori',   'voli_antiorari_piu_veloci', nnz(diffVerso > 0),      'voli', 'voli in cui i motori antiorari girano in media più veloci degli orari'
    'motori',   'diff_verso_mediana',        median(diffVerso),       'RPM',  'giri medi degli antiorari meno giri medi degli orari, mediana sui voli'
    'motori',   'diff_verso_min',            min(diffVerso),          'RPM',  'come sopra, minimo'
    'motori',   'diff_verso_max',            max(diffVerso),          'RPM',  'come sopra, massimo'
    'finestre', 'durata',                    cfg.durata,              's',    'durata delle finestre'
    'finestre', 'finestre_totali',           height(finestre),        'finestre', 'finestre complete su tutti i voli'
    'finestre', 'finestre_sane',             nnz(finestre.classe == "sana"), 'finestre', 'finestre dei voli con pale sane'
    'finestre', 'finestre_danneggiate',      nnz(finestre.classe == "danneggiata"), 'finestre', 'finestre dei voli con una pala danneggiata'
    'finestre', 'finestre_hover',            nnz(inHover),            'finestre', 'finestre dei soli voli di hover'
    'finestre', 'finestre_hover_sane',       nnz(inHover & finestre.classe == "sana"), 'finestre', 'finestre dei voli di hover con pale sane'
    'finestre', 'finestre_per_volo_mediana', median(nPerVolo),        'finestre', 'finestre complete per volo, mediana'
    'finestre', 'finestre_per_volo_min',     min(nPerVolo),           'finestre', 'come sopra, minimo'
    'finestre', 'hover_usato_mediana',       durate.usatoMediana(r),  '%',    'parte dell''hover coperta dalle finestre, mediana sui voli di hover'
    'finestre', 'hover_usato_min',           durate.usatoMin(r),      '%',    'come sopra, minimo'
    'durata',   'risoluzione',               1 / cfg.durata,          'Hz',   'risoluzione in frequenza di una finestra (1/durata)'
    'durata',   'escursione_giri_mediana',   durate.escursioneMediana(r), 'Hz', 'variazione dei giri medi dentro una finestra (5°-95° percentile), mediana sulle finestre di hover'
    'durata',   'escursione_giri_90',        durate.escursione90(r),  'Hz',   'come sopra, 90° percentile'
    'controlli', 'auc_numero_finestre',      aucTutti,                '-',    'probabilità che un volo sano abbia più finestre di uno danneggiato (0.5 = non distingue)'
    'controlli', 'auc_numero_finestre_mista', aucMista,               '-',    sprintf('come sopra, solo sessione %s', cfg.sessioneMista)
    };
ind = cell2table(ind, 'VariableNames', {'sezione', 'indicatore', 'valore', 'unita', 'descrizione'});
disp(ind(:, 1:4));
writetable(ind, fullfile(cfg.risultati, '6_indicatori.csv'));

dizionario = {
    'sessione',          '-',        'cartella della sessione'
    'file',              '-',        'nome del file .ulg'
    'tipo',              '-',        'hover, payload (hover con carico) o traiettoria'
    'classe_pct',        '%',        'danno della pala (0 = pale sane)'
    'motore_danneggiato','-',        'motore con la pala danneggiata (vuoto se sane)'
    'motore',            '-',        '2_geometria_motori: motore; 4_finestre: motore con la pala danneggiata'
    'x, y',              'm',        'parametri CA_ROTORn_PX (in avanti) e CA_ROTORn_PY (a destra): posizione del motore impostata in PX4'
    'angolo_deg',        'gradi',    'direzione del motore vista dall''alto, in senso orario dalla prua'
    'km',                '-',        'parametro CA_ROTORn_KM: coppia di reazione / spinta; il segno dà il verso di rotazione'
    'verso',             '-',        'verso di rotazione ricavato dal segno di km'
    'rpm_M1 ... rpm_M6', 'RPM',      'giri mediani del motore nell''hover, come registrati dagli ESC'
    'giriAnti, giriOrari', 'RPM',    'media dei giri mediani dei motori antiorari e orari'
    'diffVerso',         'RPM',      'giriAnti - giriOrari'
    'durataHover',       's',        'durata del tratto di hover'
    'nonValidi',         '%',        'istanti dell''hover in cui manca almeno un segnale'
    'finestre_<T>s',     'finestre', 'finestre complete di T secondi nel volo'
    'durata',            's',        'durata della finestra (T)'
    'finestreTotali',    'finestre', 'finestre complete su tutti i voli di hover'
    'finestreMediana, finestreMin', 'finestre', 'finestre complete per volo di hover: mediana e minimo'
    'usatoMediana, usatoMin', '%',   'parte dell''hover coperta dalle finestre: mediana e minimo sui voli'
    'risoluzione',       'Hz',       'risoluzione in frequenza di una finestra (1/T)'
    'escursioneMediana, escursione90', 'Hz', 'escursione dei giri nella finestra (vedi escursioneGiri): mediana e 90° percentile sulle finestre'
    'finestra',          '-',        'numero della finestra nel volo'
    'volo',              '-',        'sessione e nome del file, senza estensione'
    'classe',            '-',        'sana o danneggiata'
    'danno',             '-',        'accorciamento della pala'
    'tInizio',           's',        'inizio della finestra (tempo dall''accensione)'
    'tInizioHover',      's',        'inizio della finestra dall''inizio dell''hover'
    'giriMedi',          'RPM',      'media nella finestra dei giri medi dei sei motori'
    'escursioneGiri',    'Hz',       'variazione dei giri medi dei sei motori nella finestra, dal 5° al 95° percentile (RPM/60)'
    'riempitiAcc',       '%',        'istanti della finestra vicini a un buco riempito dell''accelerometro'
    };
writetable(cell2table(dizionario, 'VariableNames', {'colonna', 'unita', 'descrizione'}), ...
    fullfile(cfg.risultati, '0_dizionario_colonne.csv'));
fprintf('\nRisultati in %s\n', cfg.risultati);

%% Funzioni locali

function ini = iniziFinestre(valido, n)
% Indici di inizio delle finestre di n campioni, tutte dentro tratti validi. In
% ogni tratto continuo le finestre si affiancano a partire dal suo inizio: dopo
% un'interruzione si riparte subito, senza aspettare la posizione di una griglia
% fissa, e si perde meno hover. L'avanzo in fondo al tratto si scarta.
dv = diff([0; double(valido(:)); 0]);
a = find(dv == 1);
b = find(dv == -1) - 1;
ini = zeros(0, 1);
for r = 1:numel(a)
    nf = floor((b(r) - a(r) + 1) / n);
    ini = [ini; a(r) + (0:nf - 1)' * n]; %#ok<AGROW>
end
end

function e = escursioneGiri(g, ini, n)
% Differenza tra 95° e 5° percentile dei giri medi g in ogni finestra
e = zeros(numel(ini), 1);
for k = 1:numel(ini)
    q = prctile(g(ini(k):ini(k) + n - 1), [5 95]);
    e(k) = q(2) - q(1);
end
end

function tt = segnaleFinestra(X, nomi, fs)
% Timetable di una finestra, con l'asse dei tempi che parte da 0
tt = array2timetable(X, 'SampleRate', fs, 'VariableNames', cellstr(nomi));
end

function auc = aucConteggi(a, b)
% Probabilità che un elemento di a superi uno di b, con la parità contata 1/2
D = a(:) - b(:)';
auc = mean((D > 0) + 0.5 * (D == 0), 'all');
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

function s = siNo(x)
if x
    s = 'sì';
else
    s = 'no';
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
