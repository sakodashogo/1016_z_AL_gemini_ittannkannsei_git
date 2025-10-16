#!/bin/bash

# ======================================================================
# run_active_learning_cycle.sh (v4 - パス修正・ログ出力機能付き)
#
# アクティブラーニングのサイクルを完全に自動で実行する統括スクリプト。
# 全ての出力は、このスクリプトが存在するディレクトリを基準に行われます。
# ======================================================================

# --- 安全設定 ---
# エラーが発生した場合はスクリプトを停止する
set -euo pipefail

# --- 実行ロジック (パス設定のため、設定セクションより先に定義) ---
# スクリプトが存在するディレクトリの絶対パスを取得
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)


# --- 設定セクション (ここを編集してください) ---

# --- フェーズ1：アンサンブル学習の設定 ---
N_ENSEMBLES=3
# ★★★ 修正点: スクリプトの場所にchkptディレクトリを作成 ★★★
CHECKPOINT_DIR="${SCRIPT_DIR}/chkpt/my_ensemble_run_auto"

# --- フェーズ2：動的サンプリング (HDNNP-MD) の設定 ---
# ★★★ 修正点: スクリプトの場所を基準に初期構造を指定 ★★★
# run_infer.py で外挿が検知された構造のパスに手動で書き換えてください
INITIAL_STRUCTURE="${SCRIPT_DIR}/data/raw/initial_structure/POSCAR"

# ★★★ 修正点: スクリプトの場所にサンプルディレクトリを作成 ★★★
OUTPUT_DIR="${SCRIPT_DIR}/active_learning_samples_auto"

MD_STEPS=10
TEMPERATURE=500
UNCERTAINTY_THRESHOLD=0.15
SAVE_INTERVAL=1


# --- 実行ロジック (この下は変更不要) ---

# ログファイルのパスを定義
mkdir -p "${CHECKPOINT_DIR}"
LOG_FILE="${CHECKPOINT_DIR}/active_learning_cycle.log"

# 全体の出力をログファイルにリダイレクト (teeでターミナルにも表示)
{
    echo "========================================================================"
    echo "完全自動アクティブラーニングサイクルを開始します"
    echo "全体のログは ${LOG_FILE} に保存されます"
    echo "========================================================================"

    # --- フェーズ1: アンサンブルモデルの学習 ---
    echo ""
    echo "--- [フェーズ1/4] アンサンブルモデルの学習を開始します ---"
    python "${SCRIPT_DIR}/scripts/run_train.py" \
        --n-ensembles "${N_ENSEMBLES}" \
        --CHECKPOINT_DIR "${CHECKPOINT_DIR}"
    if [ $? -ne 0 ]; then echo "!!! 学習中にエラーが発生しました。"; exit 1; fi
    echo "--- アンサンブルモデルの学習が完了しました。---"

    # --- フェーズ2: 推論と外挿検知 ---
    echo ""
    echo "--- [フェーズ2/4] テストデータで推論を実行し、外挿を検知します ---"
    python "${SCRIPT_DIR}/scripts/run_infer.py" \
        --CHECKPOINT_DIR "${CHECKPOINT_DIR}"
    if [ $? -ne 0 ]; then echo "!!! 推論中にエラーが発生しました。"; exit 1; fi
    echo "--- 推論と外挿検知が完了しました。---"

    # --- フェーズ3: MD初期構造の自動選択と準備 ---
    echo ""
    echo "--- [フェーズ3/4] MDの初期構造を自動選択します ---"
    EXTRAPOLATION_SUMMARY="${CHECKPOINT_DIR}/extrapolation_summary.json"
    if [ ! -f "${EXTRAPOLATION_SUMMARY}" ]; then
        echo "!!! エラー: extrapolation_summary.json が見つかりません。"
        exit 1
    fi

    MOST_EXTRAPOLATED_FILE=$(jq -r '.most_extrapolated_file' "${EXTRAPOLATION_SUMMARY}")

    if [ -z "${MOST_EXTRAPOLATED_FILE}" ] || [ "${MOST_EXTRAPOLATED_FILE}" == "null" ]; then
        echo "!!! 警告: 外挿が検知された構造がありませんでした。アクティブサンプリングをスキップします。"
        exit 0
    fi

    PROCESSED_DIR=$(jq -r '.PROCESSED_DATA_DIR' "${CHECKPOINT_DIR}/config_used.json")
    INITIAL_NPZ_PATH="${PROCESSED_DIR}/${MOST_EXTRAPOLATED_FILE}"
    INITIAL_POSCAR_PATH="${CHECKPOINT_DIR}/initial_md_structure.poscar"

    echo "最も外挿が多かった構造: ${MOST_EXTRAPOLATED_FILE}"
    echo ".npzファイルをPOSCARに変換します..."

    python "${SCRIPT_DIR}/scripts/npz_to_poscar.py" \
        --npz-path "${INITIAL_NPZ_PATH}" \
        --output-path "${INITIAL_POSCAR_PATH}"
    if [ $? -ne 0 ]; then echo "!!! .npzからPOSCARへの変換に失敗しました。"; exit 1; fi
    echo "POSCARへの変換が完了しました: ${INITIAL_POSCAR_PATH}"

    # --- フェーズ4: 動的サンプリング ---
    echo ""
    echo "--- [フェーズ4/4] 動的サンプリング (HDNNP-MD) を開始します ---"
    MODEL_PATHS="${CHECKPOINT_DIR}/model_*.pt"

    python "${SCRIPT_DIR}/scripts/run_active_sampling.py" \
        --models ${MODEL_PATHS} \
        --initial-structure "${INITIAL_POSCAR_PATH}" \
        --output-dir "${OUTPUT_DIR}" \
        --md-steps "${MD_STEPS}" \
        --temperature "${TEMPERATURE}" \
        --uncertainty-threshold "${UNCERTAINTY_THRESHOLD}" \
        --save-interval "${SAVE_INTERVAL}"
    if [ $? -ne 0 ]; then echo "!!! 動的サンプリング中にエラーが発生しました。"; exit 1; fi

    echo "--- 動的サンプリングが正常に完了しました。---"

    echo ""
    echo "========================================================================"
    echo "アクティブラーニングサイクルが全て完了しました。"
    echo "サンプリングされた構造は ${OUTPUT_DIR} に保存されています。"
    echo "========================================================================"

} 2>&1 | tee "${LOG_FILE}"