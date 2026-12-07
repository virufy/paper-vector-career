################################################################################
# Project VECTOR: Extra analyses for the IJTD revision (manuscript 8571999)
#
# Runs the tests the reviewers asked for. Data loading and preparation follow
# run_analysis.R, with one fix: the role-type rule (see STEP 0).
#
# Quick Start (from the repository root, with vector_survey_responses_anonymized.csv present):
#   Rscript --vanilla revision_analyses.R
#
# Output: output/revision/ (revision_results.txt holds every result)
################################################################################

options(repos = c(CRAN = "https://cloud.r-project.org"))

user_lib <- path.expand("~/R/library")
if (dir.exists(user_lib)) {
  .libPaths(c(user_lib, .libPaths()))
}

for (pkg in c("boot", "lavaan", "psych", "relaimpo")) {
  if (!require(pkg, character.only = TRUE, quietly = TRUE)) {
    stop(sprintf("Missing package '%s'. Run install_dependencies.R first.", pkg))
  }
}

set.seed(42)
out_dir <- "output/revision"
dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)
sink(file.path(out_dir, "revision_results.txt"), split = TRUE)

log_section <- function(title) {
  cat("\n")
  cat(strrep("=", 80), "\n", sep = "")
  cat(title, "\n")
  cat(strrep("=", 80), "\n", sep = "")
}

try_print <- function(expr) {
  tryCatch(print(expr), error = function(e) cat("  Could not run:", conditionMessage(e), "\n"))
}

################################################################################
# DATA LOADING (same as run_analysis.R)
################################################################################

csv_file <- "vector_survey_responses_anonymized.csv"
if (!file.exists(csv_file)) {
  stop("Data not found: vector_survey_responses_anonymized.csv")
}

df_raw <- read.csv(csv_file, check.names = FALSE)
colnames(df_raw) <- make.unique(colnames(df_raw))
question_names <- paste0("q", 1:11)
colnames(df_raw)[8:18] <- question_names
df_raw[8:18] <- lapply(df_raw[8:18], function(x) as.numeric(as.character(x)))
df <- df_raw[complete.cases(df_raw[question_names]), ]

predictor_names <- paste0("q", 1:7)
outcome_name <- "q10"

################################################################################
# STEP 0: ROLE-TYPE CODING FIX AND SAMPLE CHECKS
################################################################################

log_section("STEP 0: ROLE-TYPE CODING FIX AND SAMPLE CHECKS")

# run_analysis.R matches "IT" with ignore.case = TRUE, so the letters "it" in
# "Grant Writing" (and similar words) put a volunteer in the Tech group.
# Fixed rule: keywords from run_analysis.R and generate_tables.R, with "IT"
# counted only as a separate upper-case word.
old_kw <- "App Dev|Web Dev|ML Engineering|Data Scientist|Cloud|IT|Engineer|Developer"
tech_kw <- paste0("App Dev|Web Dev|ML Engineering|Data Scientist|Cloud|Engineer|Developer|",
                  "Machine Learning|Data Sci|Cybersecurity|\\bUX\\b|acoustic")
role_old <- ifelse(grepl(old_kw, df[[6]], ignore.case = TRUE), "Tech", "Non-Tech")
df$role_type <- ifelse(
  grepl(tech_kw, df[[6]], ignore.case = TRUE) | grepl("\\bIT\\b", df[[6]]),
  "Tech",
  "Non-Tech"
)
df$career_stage <- ifelse(
  grepl("student|undergraduate|master|doctoral|phd|high school", df[[4]], ignore.case = TRUE),
  "Student",
  "Professional"
)

cat(sprintf("Complete cases: %d\n\n", nrow(df)))
print(table(old_rule = role_old, fixed_rule = df$role_type))
changed <- which(role_old != df$role_type)
cat(sprintf("\nRespondents who move group: %d. Check these role answers by hand:\n", length(changed)))
for (i in changed) {
  cat("  -", df[[6]][i], "\n")
}
cat("\nRole x career stage (fixed rule):\n")
print(table(df$role_type, df$career_stage))

school_age <- grepl("high school|middle school", df[[4]], ignore.case = TRUE)
cat(sprintf("\nRespondents who chose a school career stage (likely under 18): %d\n", sum(school_age)))

################################################################################
# STEP 1: RELIABILITY AND VALIDITY (Reviewer 1, points 1-2)
################################################################################

log_section("STEP 1: RELIABILITY AND VALIDITY (Reviewer 1, points 1-2)")

meas_model <- '
  Skill_Development =~ q1 + q2 + q3 + q4
  Networking        =~ q5 + q6 + q7
  Career_Outcomes   =~ q8 + q9 + q10 + q11
'
fit_cfa <- lavaan::cfa(meas_model, data = df, ordered = question_names)

constructs <- list(
  Skill_Development = c("q1", "q2", "q3", "q4"),
  Networking        = c("q5", "q6", "q7"),
  Career_Outcomes   = c("q8", "q9", "q10", "q11")
)

# Composite reliability and AVE from standardized loadings (Fornell & Larcker, 1981)
std <- lavaan::standardizedSolution(fit_cfa)
reliability <- do.call(rbind, lapply(names(constructs), function(cn) {
  lam <- std$est.std[std$op == "=~" & std$lhs == cn]
  data.frame(
    construct = cn,
    items = length(lam),
    loading_min = min(lam),
    loading_max = max(lam),
    alpha = suppressWarnings(psych::alpha(df[constructs[[cn]]])$total$raw_alpha),
    cr = sum(lam)^2 / (sum(lam)^2 + sum(1 - lam^2)),
    ave = mean(lam^2)
  )
}))
reliability$sqrt_ave <- sqrt(reliability$ave)
print(format(reliability, digits = 3), row.names = FALSE)
write.csv(reliability, file.path(out_dir, "reliability_validity.csv"), row.names = FALSE)

# Latent correlations: report these in 4.1, not the .865 composite correlation
lv_cor <- lavaan::lavInspect(fit_cfa, "cor.lv")
cat("\nLatent correlations between constructs:\n")
print(round(lv_cor, 3))
comp_r <- cor(rowMeans(df[constructs$Skill_Development]), rowMeans(df[constructs$Networking]))
cat(sprintf("Composite (mean-score) correlation, Skills vs Network: %.3f\n", comp_r))

r_sn <- lv_cor["Skill_Development", "Networking"]
cat(sprintf(
  "\nFornell-Larcker: sqrt(AVE) Skills = %.3f, Network = %.3f, latent r = %.3f -> %s\n",
  reliability$sqrt_ave[1], reliability$sqrt_ave[2], r_sn,
  ifelse(min(reliability$sqrt_ave[1:2]) > r_sn, "PASS", "FAIL")
))

# HTMT (Henseler et al., 2015) from polychoric and Pearson correlations
htmt <- function(R, a, b) {
  mono_a <- R[a, a][lower.tri(R[a, a])]
  mono_b <- R[b, b][lower.tri(R[b, b])]
  mean(R[a, b]) / sqrt(mean(mono_a) * mean(mono_b))
}
R_poly <- unclass(lavaan::lavCor(df[question_names], ordered = question_names))
R_pear <- cor(df[question_names])
pairs <- list(
  c("Skill_Development", "Networking"),
  c("Skill_Development", "Career_Outcomes"),
  c("Networking", "Career_Outcomes")
)
htmt_tab <- do.call(rbind, lapply(pairs, function(p) {
  data.frame(
    pair = paste(p, collapse = " - "),
    htmt_polychoric = htmt(R_poly, constructs[[p[1]]], constructs[[p[2]]]),
    htmt_pearson = htmt(R_pear, constructs[[p[1]]], constructs[[p[2]]])
  )
}))
cat("\nHTMT (cutoffs: .85 strict, .90 lenient):\n")
print(format(htmt_tab, digits = 3), row.names = FALSE)
write.csv(htmt_tab, file.path(out_dir, "htmt.csv"), row.names = FALSE)

# Alternative models: Skills and Network merged; all items on one factor
merged_model <- '
  Skill_Network   =~ q1 + q2 + q3 + q4 + q5 + q6 + q7
  Career_Outcomes =~ q8 + q9 + q10 + q11
'
one_factor_model <- 'General =~ q1 + q2 + q3 + q4 + q5 + q6 + q7 + q8 + q9 + q10 + q11'
fit_merged <- lavaan::cfa(merged_model, data = df, ordered = question_names)
fit_one <- lavaan::cfa(one_factor_model, data = df, ordered = question_names)

fit_cols <- c("chisq.scaled", "df.scaled", "cfi.scaled", "tli.scaled", "rmsea.scaled", "srmr")
model_fits <- rbind(
  three_factor = lavaan::fitMeasures(fit_cfa, fit_cols),
  skills_network_merged = lavaan::fitMeasures(fit_merged, fit_cols),
  one_factor = lavaan::fitMeasures(fit_one, fit_cols)
)
cat("\nFit of the hypothesized and alternative models:\n")
print(round(model_fits, 3))
write.csv(model_fits, file.path(out_dir, "model_comparison_fit.csv"))

cat("\nScaled chi-square difference test: 3 factors vs Skills + Network merged\n")
try_print(lavaan::lavTestLRT(fit_cfa, fit_merged))
cat("\nScaled chi-square difference test: 3 factors vs one factor (common method check)\n")
try_print(lavaan::lavTestLRT(fit_cfa, fit_one))

################################################################################
# STEP 2: SEM PATHS AND THE COMMUNICATION-NETWORKING LINK (Reviewer 2)
################################################################################

log_section("STEP 2: SEM PATHS AND THE COMMUNICATION-NETWORKING LINK (Reviewer 2)")

sem_model <- paste(meas_model, '
  Career_Outcomes ~ Skill_Development + Networking
')
fit_sem <- lavaan::sem(sem_model, data = df, ordered = question_names)
ss <- lavaan::standardizedSolution(fit_sem)
paths <- ss[ss$op == "~" | (ss$op == "~~" & ss$lhs != ss$rhs),
            c("lhs", "op", "rhs", "est.std", "se", "pvalue", "ci.lower", "ci.upper")]
cat("Structural paths and latent covariance for Figure 2 (standardized):\n")
print(format(paths, digits = 3), row.names = FALSE)
cat(sprintf("\nR-squared of Career_Outcomes in the SEM: %.3f\n",
            lavaan::lavInspect(fit_sem, "r2")["Career_Outcomes"]))

cat("\nSpearman correlations of Communication (q2) with the network items:\n")
print(round(cor(df$q2, df[c("q5", "q6", "q7")], method = "spearman"), 3))

# Alternative model: Skills -> Networking -> Career Outcomes (equivalent fit)
med_model <- paste(meas_model, '
  Networking      ~ a * Skill_Development
  Career_Outcomes ~ b * Networking + c * Skill_Development
  indirect := a * b
  total    := c + a * b
')
cat("\nBootstrapping the indirect effect (1,000 resamples; this can take several minutes)...\n")
fit_med <- tryCatch(
  suppressWarnings(lavaan::sem(med_model, data = df, ordered = question_names,
                               se = "bootstrap", bootstrap = 1000)),
  error = function(e) {
    cat("  Bootstrap failed (", conditionMessage(e), "); using standard errors instead.\n")
    lavaan::sem(med_model, data = df, ordered = question_names)
  }
)
med <- lavaan::parameterEstimates(fit_med, standardized = TRUE, boot.ci.type = "perc")
med <- med[med$label %in% c("a", "b", "c", "indirect", "total"),
           c("label", "lhs", "op", "rhs", "est", "se", "pvalue", "ci.lower", "ci.upper", "std.all")]
print(format(med, digits = 3), row.names = FALSE)
write.csv(med, file.path(out_dir, "mediation_skills_network_career.csv"), row.names = FALSE)

################################################################################
# STEP 3: EARLY VS LATE RESPONDERS (Reviewer 1 point 3, Reviewer 2)
################################################################################

log_section("STEP 3: EARLY VS LATE RESPONDERS (Reviewer 1 point 3, Reviewer 2)")

# Late respondents stand in for non-respondents (Armstrong & Overton, 1977)
parse_time <- function(x) {
  x <- as.character(x)
  x[x == ""] <- NA
  if (all(is.na(x))) {
    return(NULL)
  }
  out <- tryCatch(
    as.POSIXct(x, tz = "UTC", tryFormats = c(
      "%Y/%m/%d %I:%M:%S %p", "%m/%d/%Y %I:%M:%S %p",
      "%m/%d/%Y %H:%M:%S", "%Y-%m-%d %H:%M:%S", "%Y/%m/%d %H:%M:%S",
      "%d/%m/%Y %H:%M:%S", "%m/%d/%Y %H:%M", "%Y-%m-%d"
    )),
    error = function(e) NULL
  )
  if (is.null(out) || mean(is.na(out)) > 0.2) NULL else out
}

ts <- NULL
for (col in c(2, 1)) {
  ts <- parse_time(df[[col]])
  if (!is.null(ts)) {
    cat(sprintf("Timestamps read from column %d.\n", col))
    break
  }
}

if (is.null(ts)) {
  cat("No usable timestamps found in columns 1-2. Early vs late test skipped.\n")
} else {
  cat(sprintf("Survey responses received from %s to %s\n",
              format(min(ts, na.rm = TRUE), "%Y-%m-%d"), format(max(ts, na.rm = TRUE), "%Y-%m-%d")))
  ord <- order(ts)
  k <- floor(nrow(df) / 3)
  early <- df[ord[1:k], ]
  late <- df[ord[(nrow(df) - k + 1):nrow(df)], ]

  wave <- do.call(rbind, lapply(question_names, function(q) {
    w <- suppressWarnings(wilcox.test(early[[q]], late[[q]], exact = FALSE))
    data.frame(
      item = q,
      mean_early = mean(early[[q]]), mean_late = mean(late[[q]]),
      median_early = median(early[[q]]), median_late = median(late[[q]]),
      W = unname(w$statistic), p = w$p.value
    )
  }))
  wave$p_holm <- p.adjust(wave$p, method = "holm")
  cat(sprintf("Early n = %d, late n = %d (first and last thirds by submission time)\n", k, k))
  print(format(wave, digits = 3), row.names = FALSE)
  write.csv(wave, file.path(out_dir, "early_vs_late.csv"), row.names = FALSE)

  wave_group <- c(rep("early", k), rep("late", k))
  fisher_p <- function(a, b) {
    tryCatch(format(fisher.test(table(a, b))$p.value, digits = 3), error = function(e) "n/a")
  }
  cat("\nRole mix early vs late, Fisher p =", fisher_p(wave_group, c(early$role_type, late$role_type)), "\n")
  cat("Career stage mix early vs late, Fisher p =", fisher_p(wave_group, c(early$career_stage, late$career_stage)), "\n")
}

################################################################################
# STEP 4: LMG WITH CIs, ADJUSTED R2 AND DIFFERENCE TESTS (Reviewer 1 point 4)
################################################################################

log_section("STEP 4: LMG WITH CIs, ADJUSTED R2 AND DIFFERENCE TESTS (Reviewer 1 point 4)")

# Same model as run_analysis.R (outcome q10). diff_ci: bootstrap CI of
# (top predictor minus this predictor); top_differs = "yes" when it excludes 0.
lmg_with_ci <- function(dat, label, R = 1000) {
  model_data <- as.data.frame(scale(dat[predictor_names]))
  model_data$y <- as.numeric(scale(dat[[outcome_name]]))
  m <- lm(y ~ ., data = model_data)
  est <- relaimpo::calc.relimp(m, type = "lmg", rela = TRUE)$lmg * 100

  boot_fn <- function(d, idx) {
    tryCatch(
      relaimpo::calc.relimp(lm(y ~ ., data = d[idx, ]), type = "lmg", rela = TRUE)$lmg * 100,
      error = function(e) rep(NA_real_, length(predictor_names))
    )
  }
  b <- boot::boot(model_data, boot_fn, R = R)
  colnames(b$t) <- names(est)
  top <- names(which.max(est))
  diffs <- b$t[, top] - b$t

  res <- data.frame(
    group = label,
    n = nrow(dat),
    r_squared = summary(m)$r.squared,
    adj_r_squared = summary(m)$adj.r.squared,
    failed_resamples = sum(is.na(b$t[, 1])),
    variable = names(est),
    lmg_pct = as.numeric(est),
    ci_lower = apply(b$t, 2, quantile, probs = 0.025, na.rm = TRUE),
    ci_upper = apply(b$t, 2, quantile, probs = 0.975, na.rm = TRUE),
    diff_ci_lower = apply(diffs, 2, quantile, probs = 0.025, na.rm = TRUE),
    diff_ci_upper = apply(diffs, 2, quantile, probs = 0.975, na.rm = TRUE)
  )
  res$top_differs <- ifelse(res$variable == top, "top", ifelse(res$diff_ci_lower > 0, "yes", "no"))
  res[order(-res$lmg_pct), ]
}

groups <- list(
  "Full sample" = df,
  "Tech (fixed rule)" = df[df$role_type == "Tech", ],
  "Non-Tech (fixed rule)" = df[df$role_type == "Non-Tech", ],
  "Tech (old rule)" = df[role_old == "Tech", ],
  "Non-Tech (old rule)" = df[role_old == "Non-Tech", ],
  "Student" = df[df$career_stage == "Student", ],
  "Professional" = df[df$career_stage == "Professional", ],
  "Full sample without school-age respondents" = df[!school_age, ]
)

cat("Running 8 bootstrap analyses (1,000 resamples each)...\n")
lmg_all <- do.call(rbind, lapply(names(groups), function(g) lmg_with_ci(groups[[g]], g)))
rownames(lmg_all) <- NULL
write.csv(lmg_all, file.path(out_dir, "lmg_by_group_with_ci.csv"), row.names = FALSE)

for (g in names(groups)) {
  x <- lmg_all[lmg_all$group == g, ]
  cat(sprintf("\n%s: n = %d, R2 = %.3f, adjusted R2 = %.3f, failed resamples = %d\n",
              g, x$n[1], x$r_squared[1], x$adj_r_squared[1], x$failed_resamples[1]))
  print(format(x[, c("variable", "lmg_pct", "ci_lower", "ci_upper",
                     "diff_ci_lower", "diff_ci_upper", "top_differs")], digits = 3),
        row.names = FALSE)
}

################################################################################
# STEP 5: FORMAL TEST OF THE CROSS-TRAINING PATTERN (Reviewer 1 points 4-5)
################################################################################

log_section("STEP 5: FORMAL TEST OF THE CROSS-TRAINING PATTERN (Reviewer 1 points 4-5)")

# Do technical (q1) and leadership (q3) skills relate differently to q10
# for non-technical volunteers? Look at the q1:non_tech and q3:non_tech rows.
int_data <- as.data.frame(scale(df[predictor_names]))
int_data$y <- as.numeric(scale(df[[outcome_name]]))
int_data$non_tech <- as.numeric(df$role_type == "Non-Tech")
m_int <- lm(y ~ q1 + q2 + q3 + q4 + q5 + q6 + q7 + non_tech + q1:non_tech + q3:non_tech, data = int_data)
print(round(summary(m_int)$coefficients, 3))

################################################################################
# STEP 6: QUALITATIVE CHECKS (Reviewer 1 point 6, Reviewer 2) - optional files
################################################################################

log_section("STEP 6: QUALITATIVE CHECKS (Reviewer 1 point 6, Reviewer 2)")

# input/second_coding.csv: one row per respondent and theme, columns
# respondent_id, theme, coder1, coder2 (1 = theme present, 0 = absent)
kappa_file <- "input/second_coding.csv"
if (file.exists(kappa_file)) {
  codes <- read.csv(kappa_file)
  kap <- do.call(rbind, lapply(split(codes, codes$theme), function(d) {
    data.frame(
      theme = d$theme[1],
      n = nrow(d),
      agreement_pct = 100 * mean(d$coder1 == d$coder2),
      kappa = tryCatch(psych::cohen.kappa(cbind(d$coder1, d$coder2))$kappa,
                       error = function(e) NA_real_)
    )
  }))
  cat("Agreement between the two coders by theme:\n")
  print(format(kap, digits = 3), row.names = FALSE)
  write.csv(kap, file.path(out_dir, "second_coder_kappa.csv"), row.names = FALSE)
} else {
  cat("No input/second_coding.csv yet. Coder agreement skipped.\n")
}

# input/theme_codes.csv: one row per open-text respondent, column role_type
# ("Tech"/"Non-Tech", fixed rule) and one 0/1 column per theme
theme_file <- "input/theme_codes.csv"
if (file.exists(theme_file)) {
  th <- read.csv(theme_file, check.names = FALSE)
  theme_cols <- setdiff(names(th), c("respondent_id", "role_type"))
  by_role <- do.call(rbind, lapply(theme_cols, function(t) {
    data.frame(
      theme = t,
      tech_pct = 100 * mean(th[[t]][th$role_type == "Tech"]),
      non_tech_pct = 100 * mean(th[[t]][th$role_type == "Non-Tech"]),
      fisher_p = tryCatch(fisher.test(table(th$role_type, th[[t]]))$p.value,
                          error = function(e) NA_real_)
    )
  }))
  cat(sprintf("\nTheme prevalence by role (Tech n = %d, Non-Tech n = %d):\n",
              sum(th$role_type == "Tech"), sum(th$role_type == "Non-Tech")))
  print(format(by_role, digits = 3), row.names = FALSE)
  write.csv(by_role, file.path(out_dir, "themes_by_role.csv"), row.names = FALSE)
} else {
  cat("No input/theme_codes.csv yet. Themes by role skipped.\n")
}

################################################################################
# FINAL SUMMARY
################################################################################

capture.output(sessionInfo(), file = file.path(out_dir, "session_info.txt"))
cat("\nDone. Send output/revision/revision_results.txt\n")
sink()
