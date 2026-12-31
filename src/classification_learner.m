%% classification_learner.m
% Prepara la tabella delle feature da aprire nel Classification Learner.
%
% L'app addestra e confronta i classificatori. Qui si fa solo ciò che l'app non
% fa: togliere a ogni volo le vibrazioni normali della sua giornata.
%
% Uso: run('src/classification_learner.m') dalla cartella del progetto, dopo
% estrai_feature.m. Poi Apps > Classification Learner > New Session > From
% Workspace: dati 'tabella', risposta 'classe', validazione 'partizione'.
% Uscita: processed_data/classification_learner/tabella.mat

%% 1. Feature
% Le 12 energie di vibrazione calcolate con la funzione del Diagnostic Feature
% Designer. In scala logaritmica conta il rapporto tra due energie ("il
% doppio"), non la differenza.
radice = fileparts(fileparts(mfilename('fullpath')));
if isempty(radice), radice = pwd; end     % esecuzione per sezioni: cartella corrente = cartella del progetto
ingresso = fullfile(radice, 'results', 'estrai_feature', '1_feature.csv');
opts = setvartype(detectImportOptions(ingresso), {'volo', 'sessione', 'classe'}, 'string');
T = readtable(ingresso, opts);
nomi = T.Properties.VariableNames(endsWith(T.Properties.VariableNames, ["_1x" "_2x"]));
X = log10(T{:, nomi});

%% 2. Confronto con i voli sani della stessa giornata
% Dal 04/06 il drone vibra di più anche a pale sane: senza questo passaggio il
% modello riconosce la giornata e non il danno. A ogni volo si toglie la media
% dei voli sani della stessa giornata, escluso il volo stesso.
voli = unique(T(:, {'volo', 'sessione', 'classe'}));
mediane = splitapply(@(x) median(x, 1), X, findgroups(T.volo));
for v = 1:height(voli)
    sani = voli.classe == "sana" & voli.sessione == voli.sessione(v) & voli.volo ~= voli.volo(v);
    righe = T.volo == voli.volo(v);
    X(righe, :) = X(righe, :) - mean(mediane(sani, :), 1);
end

%% 3. Tabella e divisione dei dati
% L'unico volo sano del 05/06 non ha altri voli sani con cui confrontarsi: il
% risultato è NaN e si toglie.
% La partizione dice all'app di provare ogni modello su una giornata intera che
% non ha visto in addestramento.
ok = ~isnan(X(:, 1));
tabella = array2table(X(ok, :), 'VariableNames', nomi);
tabella.classe = categorical(T.classe(ok), ["sana" "danneggiata"]);
partizione = cvpartition('CustomPartition', findgroups(T.sessione(ok)));

uscita = fullfile(radice, 'processed_data', 'classification_learner');
if ~isfolder(uscita), mkdir(uscita); end
save(fullfile(uscita, 'tabella.mat'), 'tabella', 'partizione');
fprintf('Finestre: %d (%d sane, %d danneggiate), feature: %d, giornate: %d\n', height(tabella), ...
    nnz(tabella.classe == "sana"), nnz(tabella.classe == "danneggiata"), numel(nomi), partizione.NumTestSets);
