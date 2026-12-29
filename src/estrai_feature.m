%% estrai_feature.m
% Feature di ogni finestra di hover, su tutti i voli (revisione del 4/01/2027).
%
%   1. energia delle vibrazioni, con la funzione esportata dal Diagnostic
%      Feature Designer (diagnosticFeatures.m);
%   2. controllo: gli stessi valori con un calcolo indipendente;
%   3. differenze di giri e comandi tra motori con lo stesso verso;
%   4. quali feature distinguono il danno, e quali la sessione.
%
% Uso: run('src/estrai_feature.m') dalla cartella del progetto, dopo
%      crea_finestre.m.
% Uscite: results/estrai_feature/: 1_feature.csv (una riga per finestra),
%         tabelle CSV, figura PNG e 0_dizionario_colonne.csv.

%% 0. Impostazioni
clear; clc; close all;

percorso = mfilename('fullpath');
if isempty(percorso)
    cfg.root = pwd;                       % esecuzione per sezioni: cartella corrente = cartella del progetto
else
    cfg.root = fileparts(fileparts(percorso));
end
addpath(fullfile(cfg.root, 'src'));       % per diagnosticFeatures.m
cfg.ingresso  = fullfile(cfg.root, 'processed_data', 'crea_finestre', 'finestre.mat');
cfg.geometria = fullfile(cfg.root, 'results', 'crea_finestre', '2_geometria_motori.csv');
cfg.risultati = fullfile(cfg.root, 'results', 'estrai_feature');
cfg.fs     = 1000;          % Hz
cfg.banda1 = [75 135];      % Hz, frequenza di rotazione (1x) di tutti e sei i motori
cfg.banda2 = [165 255];     % Hz, seconda armonica (2x)
if ~isfolder(cfg.risultati), mkdir(cfg.risultati); end

%% 1. Energia delle vibrazioni (Diagnostic Feature Designer)
% diagnosticFeatures.m ripete i calcoli fatti nell'app: spettro di Welch di ogni
% asse e integrale dello spettro in due bande (Band Power). Se un calcolo
% fallisce la funzione restituisce NaN senza avvisare: per questo si controlla.
% I picchi (PeakAmp1) non si usano: se i giri cambiano dentro la finestra la riga
% si allarga e il picco si abbassa, quindi dipendono da quanto è fermo l'hover.

fprintf('\n=== 1. Energia delle vibrazioni ===\n');
load(cfg.ingresso, 'finestre');
fprintf('Finestre: %d. Calcolo in corso...\n', height(finestre));
condizioni = {'finestra', 'volo', 'sessione', 'tipo', 'classe', 'danno', 'motore'};
F = diagnosticFeatures(finestre(:, {'giroscopio', 'accelerometro', 'volo', 'classe', 'danno', 'motore'}));

% Nome dato dall'app -> nome leggibile
nomi = ["giroscopio_ps_spec"          "gyr_x_1x"
        "giroscopio_ps_1_spec"        "gyr_y_1x"
        "giroscopio_ps_2_spec"        "gyr_z_1x"
        "accelerometro_ps_spec"       "acc_x_1x"
        "accelerometro_ps_1_spec"     "acc_y_1x"
        "accelerometro_ps_2_spec"     "acc_z_1x"
        "giroscopio_ps_spec_1"        "gyr_x_2x"
        "giroscopio_ps_1_spec_1"      "gyr_y_2x"
        "giroscopio_ps_2_spec_1"      "gyr_z_2x"
        "accelerometro_ps_spec_1"     "acc_x_2x"
        "accelerometro_ps_1_spec_1"   "acc_y_2x"
        "accelerometro_ps_2_spec_1"   "acc_z_2x"];
vibrazioni = nomi(:, 2)';
T = finestre(:, condizioni);
for k = 1:size(nomi, 1)
    T.(nomi(k, 2)) = F.(nomi(k, 1) + "/BandPower");
end
assert(isequal(string(F.volo), string(finestre.volo)), 'Ordine delle finestre diverso da quello di partenza.');
assert(~any(isnan(T{:, vibrazioni}), 'all'), 'Alcune feature sono NaN: un calcolo di diagnosticFeatures.m è fallito.');

%% 2. Controllo con un calcolo indipendente
% Si rifà il conto con poche righe scritte a mano (energiaBanda): se i valori
% coincidono, il codice generato dall'app fa quello che pensiamo e ogni riga
% corrisponde alla sua finestra. Si misura anche l'effetto della media del
% segnale, che l'app non toglie: sull'asse z dell'accelerometro c'è la gravità, e
% una piccola parte della sua energia potrebbe finire nelle bande.

fprintf('\n=== 2. Controllo ===\n');
nF = height(finestre);
mio = zeros(nF, 12);
senzaMedia = zeros(nF, 12);
for i = 1:nF
    X = [finestre.giroscopio{i}{:, :}, finestre.accelerometro{i}{:, :}];
    mio(i, :) = [energiaBanda(X, cfg.fs, cfg.banda1), energiaBanda(X, cfg.fs, cfg.banda2)];
    X = X - mean(X, 1);
    senzaMedia(i, :) = [energiaBanda(X, cfg.fs, cfg.banda1), energiaBanda(X, cfg.fs, cfg.banda2)];
end
app = T{:, vibrazioni};
erroreMax = 100 * max(abs(mio ./ app - 1), [], 'all');
effettoMedia = 100 * max(abs(senzaMedia ./ app - 1), [], 1);
fprintf('Differenza massima dal calcolo indipendente: %.2g%%\n', erroreMax);
fprintf('Effetto massimo della media del segnale: %.2g%% (%s)\n', max(effettoMedia), ...
    vibrazioni(find(effettoMedia == max(effettoMedia), 1)));
if erroreMax > 0.01
    warning('I valori dell''app e del calcolo indipendente non coincidono: controllare prima di proseguire.');
end

%% 3. Differenze tra motori con lo stesso verso
% Una pala accorciata spinge meno, quindi il controllo fa girare di più quel
% motore. Non si usano i giri assoluti, che cambiano con la giornata, ma lo
% scarto di ogni motore dalla media dei tre che girano nello stesso verso (i due
% gruppi hanno giri diversi già a pale sane). Il motore danneggiato non è noto,
% quindi per ogni finestra si tiene lo scarto più alto:
%   giri_scarto  giri;
%   cmd_scarto   comando inviato al motore;
%   resa_scarto  giri / comando: una pala più corta frena meno, quindi a parità
%                di comando il motore gira di più [ipotesi da verificare].
% Sui 35 hover (29/12) queste tre feature non distinguono il danno: le differenze
% naturali tra i motori sono più grandi. Restano qui per documentarlo, ma non
% entrano nel classificatore.

geometria = readtable(cfg.geometria, 'TextType', 'string');
gruppi = {find(geometria.verso == "antiorario")', find(geometria.verso == "orario")'};
motori = ["giri_scarto" "cmd_scarto" "resa_scarto"];
S = zeros(nF, 3);
for i = 1:nF
    m = mean(finestre.motori{i}{:, :}, 1);        % giri di M1...M6, poi comandi di M1...M6
    giri = m(1:6);
    cmd = m(7:12);
    S(i, :) = [scartoMassimo(giri, gruppi), scartoMassimo(cmd, gruppi), scartoMassimo(giri ./ cmd, gruppi)];
end
T = [T, array2table(S, 'VariableNames', cellstr(motori))];
writetable(T, fullfile(cfg.risultati, '1_feature.csv'));

%% 4. Danno o sessione?
% Per ogni feature si fanno dei confronti con l'AUC, la probabilità che un volo
% del primo gruppo abbia un valore più alto di uno del secondo (0.5 = la feature
% non distingue i due gruppi, 1 o 0 = li separa del tutto):
%   - danneggiati contro sani (danno_...): deve essere lontana da 0.5, e dalla
%     stessa parte in tutte le sessioni;
%   - una sessione contro l'altra a parità di danno (sessione_...): se è lontana
%     da 0.5 la feature riconosce la giornata e può ingannare il classificatore;
%   - traiettoria o payload contro hover a pale sane (tipo_...): se è lontana da
%     0.5 il tipo di volo cambia la vibrazione, e quei voli non si possono
%     mescolare agli hover senza tenerne conto.
% L'unità è il volo (mediana delle sue finestre), perché le finestre di uno
% stesso volo si somigliano e non contano come prove indipendenti. Alcuni gruppi
% sono molto piccoli: i numeri dei voli sono in 4_confronti.csv.

fprintf('\n=== 4. Danno o sessione? ===\n');
feature = [vibrazioni motori];
[g, voli] = findgroups(T(:, {'volo', 'sessione', 'tipo', 'danno', 'motore'}));
med = splitapply(@(x) median(x, 1), T{:, feature}, g);
q25 = splitapply(@(x) prctile(x, 25, 1), T{:, feature}, g);
q75 = splitapply(@(x) prctile(x, 75, 1), T{:, feature}, g);
writetable([voli, array2table(med, 'VariableNames', cellstr(feature))], fullfile(cfg.risultati, '4_mediane_per_volo.csv'));

s1 = voli.sessione == "2026-05-27";
s2 = voli.sessione == "2026-06-04";
s4 = voli.sessione == "2026-06-12";
h = voli.tipo == "hover";
d0 = voli.danno == "0%";
d5 = voli.danno == "5%";
d10 = voli.danno == "10%";
confronti = {                                                   % colonna, primo gruppo, secondo gruppo
    'danno_hover',         h & ~d0,             h & d0
    'danno_27_05',         h & ~d0 & s1,        h & d0 & s1
    'danno_04_06',         h & ~d0 & s2,        h & d0 & s2
    'danno5_27_05',        h & d5 & s1,         h & d0 & s1
    'danno10_hover',       h & d10,             h & d0
    'danno_dal_04_06',     ~d0 & ~s1,           d0 & ~s1        % tutti i tipi di volo
    'danno5_dal_04_06',    d5 & ~s1,            d0 & ~s1
    'danno10_dal_04_06',   d10 & ~s1,           d0 & ~s1
    'sessione_sani',       h & d0 & s2,         h & d0 & s1
    'sessione_danno10',    h & d10 & s4,        h & d10 & s2
    'tipo_traiettoria',    voli.tipo == "traiettoria" & d0 & s2, h & d0 & s2
    'tipo_payload',        voli.tipo == "payload" & d10,         h & d10 & s4 & voli.motore == "M2"};
numeri = table(confronti(:, 1), cellfun(@nnz, confronti(:, 2)), cellfun(@nnz, confronti(:, 3)), ...
    'VariableNames', {'confronto', 'voli_gruppo1', 'voli_gruppo2'});
disp(numeri);
writetable(numeri, fullfile(cfg.risultati, '4_confronti.csv'));
A = zeros(numel(feature), size(confronti, 1));
for c = 1:size(confronti, 1)
    for k = 1:numel(feature)
        A(k, c) = auc(med(confronti{c, 2}, k), med(confronti{c, 3}, k));    % NaN se un gruppo è vuoto
    end
end
separabilita = [table(feature', 'VariableNames', {'feature'}), array2table(A, 'VariableNames', confronti(:, 1)')];
disp(separabilita(:, 1:9));
disp(separabilita(:, [1 10:end]));
writetable(separabilita, fullfile(cfg.risultati, '4_separabilita.csv'));

% Ogni feature volo per volo, in ordine di tempo: colore = danno, simbolo = tipo di volo
nV = height(voli);
fig = figure('Position', [50 50 1500 1100]);
try
    fig.Theme = 'light';
catch
end
tl = tiledlayout(fig, 5, 3, 'TileSpacing', 'compact', 'Padding', 'compact');
livelli = {d0, 'pale sane', [0 0.45 0.74]; d5, 'pala al 5%', [0.93 0.69 0.13]; d10, 'pala al 10%', [0.85 0.33 0.10]};
simboli = {"hover", 'o'; "payload", '^'; "traiettoria", 's'};
confini = find(voli.sessione(1:end - 1) ~= voli.sessione(2:end)) + 0.5;
for k = 1:numel(feature)
    ax = nexttile(tl);
    hold(ax, 'on'); grid(ax, 'on');
    for l = 1:3
        for s = 1:3
            x = find(livelli{l, 1} & voli.tipo == simboli{s, 1});
            if isempty(x), continue; end
            errorbar(ax, x, med(x, k), med(x, k) - q25(x, k), q75(x, k) - med(x, k), simboli{s, 2}, 'Color', livelli{l, 3}, ...
                'MarkerFaceColor', livelli{l, 3}, 'MarkerSize', 4, 'CapSize', 0, ...
                'DisplayName', livelli{l, 2} + ", " + simboli{s, 1});
        end
    end
    xline(ax, confini, ':', 'HandleVisibility', 'off');
    if k <= numel(vibrazioni)
        ax.YScale = 'log';
    end
    xlim(ax, [0 nV + 1]);
    title(ax, feature(k), 'Interpreter', 'none');
    if k == 1
        lg = legend(ax, 'Orientation', 'horizontal');
        lg.Layout.Tile = 'north';
    end
end
xlabel(tl, "voli in ordine di tempo; linee tratteggiate: cambio di sessione (" + strjoin(string(unique(voli.sessione, 'stable'))', ", ") + ")");
ylabel(tl, 'mediana sulle finestre del volo; barre: dal 25° al 75° percentile');
exportgraphics(fig, fullfile(cfg.risultati, '4_feature_per_volo.png'), 'Resolution', 150);

%% 5. Indicatori e dizionario delle colonne

ind = {
    'finestre',               nF,                 'finestre', 'finestre con tutte le feature calcolate'
    'feature_vibrazione',     numel(vibrazioni),  'feature',  'energie di banda di giroscopio e accelerometro'
    'feature_motori',         numel(motori),      'feature',  'scarti di giri e comandi tra motori con lo stesso verso'
    'errore_calcolo',         erroreMax,          '%',        'differenza massima tra le energie dell''app e il calcolo indipendente'
    'effetto_media',          max(effettoMedia),  '%',        'variazione massima delle energie togliendo la media del segnale'
    };
writetable(cell2table(ind, 'VariableNames', {'indicatore', 'valore', 'unita', 'descrizione'}), ...
    fullfile(cfg.risultati, '5_indicatori.csv'));

dizionario = {
    'finestra, volo, sessione, tipo, classe, danno, motore', '-', 'come in results/crea_finestre/0_dizionario_colonne.csv'
    'gyr_<asse>_1x, gyr_<asse>_2x', '(rad/s)^2', 'energia del giroscopio nella banda 1x (75-135 Hz) o 2x (165-255 Hz)'
    'acc_<asse>_1x, acc_<asse>_2x', '(m/s^2)^2', 'energia dell''accelerometro nelle stesse bande'
    'giri_scarto',      '%', 'scarto massimo dei giri di un motore dalla media dei tre con lo stesso verso'
    'cmd_scarto',       '%', 'come sopra, comando inviato al motore'
    'resa_scarto',      '%', 'come sopra, rapporto giri / comando'
    'danno_hover',      '-', 'AUC: voli danneggiati contro sani, solo hover, tutte le sessioni (0.5 = non distingue)'
    'danno_27_05, danno_04_06', '-', 'come sopra, in una sola sessione'
    'danno5_27_05',     '-', 'AUC: hover al 5% contro sani, sessione 27/05'
    'danno10_hover',    '-', 'AUC: hover al 10% contro sani, tutte le sessioni'
    'danno_dal_04_06',  '-', 'AUC: danneggiati contro sani dal 04/06 in poi, tutti i tipi di volo; danno5_ e danno10_: solo quel danno'
    'sessione_sani',    '-', 'AUC: hover sani del 04/06 contro hover sani del 27/05 (lontana da 0.5 = riconosce la sessione)'
    'sessione_danno10', '-', 'AUC: hover al 10% del 12/06 contro quelli del 04/06'
    'tipo_traiettoria', '-', 'AUC: traiettorie sane contro hover sani, sessione 04/06 (lontana da 0.5 = riconosce il tipo di volo)'
    'tipo_payload',     '-', 'AUC: hover con payload contro hover senza, pala di M2 al 10%, sessione 12/06'
    'voli_gruppo1, voli_gruppo2', 'voli', 'numero di voli dei due gruppi confrontati'
    };
writetable(cell2table(dizionario, 'VariableNames', {'colonna', 'unita', 'descrizione'}), ...
    fullfile(cfg.risultati, '0_dizionario_colonne.csv'));
fprintf('\nRisultati in %s\n', cfg.risultati);

%% Funzioni locali

function E = energiaBanda(X, fs, banda)
% Energia di ogni colonna di X nella banda: spettro di Welch con gli stessi
% parametri dell'app (8 tratti sovrapposti al 50%, finestra di Hamming), poi
% integrale con la regola dei trapezi
L = fix(size(X, 1) / 4.5);
[P, f] = pwelch(X, hamming(L), fix(L / 2), [], fs);
in = f >= banda(1) & f <= banda(2);
E = trapz(f(in), P(in, :), 1);
end

function s = scartoMassimo(v, gruppi)
% Scarto più alto di un motore dalla media del suo gruppo, in % della media
s = -Inf;
for k = 1:numel(gruppi)
    w = v(gruppi{k});
    s = max(s, 100 * max(w / mean(w) - 1));
end
end

function p = auc(a, b)
% Probabilità che un valore di a superi uno di b, con la parità contata 1/2
D = a(:) - b(:)';
p = mean((D > 0) + 0.5 * (D == 0), 'all');
end
