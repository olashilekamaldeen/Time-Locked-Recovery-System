;; Time-Locked Recovery System
;; A robust contract for secure account recovery with time delays

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-time-lock-active (err u104))
(define-constant err-no-recovery-pending (err u105))
(define-constant err-invalid-time-lock (err u106))
(define-constant err-self-recovery (err u107))
(define-constant err-already-recovered (err u108))

;; Data Variables
(define-data-var min-time-lock uint u144) ;; ~1 day in blocks
(define-data-var max-time-lock uint u4320) ;; ~30 days in blocks
(define-data-var recovery-fee uint u1000000) ;; 1 STX in microSTX

;; Data Maps
(define-map recovery-configs
    principal
    {
        guardian: principal,
        time-lock-period: uint,
        active: bool,
        last-updated: uint
    }
)

(define-map pending-recoveries
    principal
    {
        new-owner: principal,
        initiated-at: uint,
        guardian: principal,
        executed: bool
    }
)

(define-map recovery-history
    {account: principal, recovery-id: uint}
    {
        old-owner: principal,
        new-owner: principal,
        timestamp: uint,
        guardian: principal
    }
)

(define-map account-recovery-count principal uint)

;; Read-only functions
(define-read-only (get-recovery-config (account principal))
    (ok (map-get? recovery-configs account))
)

(define-read-only (get-pending-recovery (account principal))
    (ok (map-get? pending-recoveries account))
)

(define-read-only (get-recovery-history (account principal) (recovery-id uint))
    (ok (map-get? recovery-history {account: account, recovery-id: recovery-id}))
)

(define-read-only (get-recovery-count (account principal))
    (ok (default-to u0 (map-get? account-recovery-count account)))
)

(define-read-only (get-min-time-lock)
    (ok (var-get min-time-lock))
)

(define-read-only (get-max-time-lock)
    (ok (var-get max-time-lock))
)

(define-read-only (get-recovery-fee)
    (ok (var-get recovery-fee))
)

(define-read-only (is-recovery-ready (account principal))
    (match (map-get? pending-recoveries account)
        pending-recovery
        (let ((time-lock (get time-lock-period (unwrap! (map-get? recovery-configs account) (err err-not-found)))))
            (ok (and 
                (not (get executed pending-recovery))
                (>= block-height (+ (get initiated-at pending-recovery) time-lock))
            ))
        )
        (ok false)
    )
)

;; Public functions
(define-public (setup-recovery (guardian principal) (time-lock-period uint))
    (begin
        (asserts! (not (is-eq tx-sender guardian)) err-self-recovery)
        (asserts! (>= time-lock-period (var-get min-time-lock)) err-invalid-time-lock)
        (asserts! (<= time-lock-period (var-get max-time-lock)) err-invalid-time-lock)
        (asserts! (is-none (map-get? recovery-configs tx-sender)) err-already-exists)
        
        (map-set recovery-configs tx-sender
            {
                guardian: guardian,
                time-lock-period: time-lock-period,
                active: true,
                last-updated: block-height
            }
        )
        (ok true)
    )
)

(define-public (update-recovery-config (guardian principal) (time-lock-period uint))
    (let ((config (unwrap! (map-get? recovery-configs tx-sender) err-not-found)))
        (asserts! (not (is-eq tx-sender guardian)) err-self-recovery)
        (asserts! (>= time-lock-period (var-get min-time-lock)) err-invalid-time-lock)
        (asserts! (<= time-lock-period (var-get max-time-lock)) err-invalid-time-lock)
        (asserts! (is-none (map-get? pending-recoveries tx-sender)) err-time-lock-active)
        
        (map-set recovery-configs tx-sender
            (merge config {
                guardian: guardian,
                time-lock-period: time-lock-period,
                last-updated: block-height
            })
        )
        (ok true)
    )
)

(define-public (initiate-recovery (account principal) (new-owner principal))
    (let (
        (config (unwrap! (map-get? recovery-configs account) err-not-found))
        (fee (var-get recovery-fee))
    )
        (asserts! (is-eq tx-sender (get guardian config)) err-unauthorized)
        (asserts! (get active config) err-unauthorized)
        (asserts! (is-none (map-get? pending-recoveries account)) err-time-lock-active)
        (asserts! (not (is-eq account new-owner)) err-self-recovery)
        
        (try! (stx-transfer? fee tx-sender contract-owner))
        
        (map-set pending-recoveries account
            {
                new-owner: new-owner,
                initiated-at: block-height,
                guardian: tx-sender,
                executed: false
            }
        )
        (ok true)
    )
)

(define-public (execute-recovery (account principal))
    (let (
        (config (unwrap! (map-get? recovery-configs account) err-not-found))
        (pending (unwrap! (map-get? pending-recoveries account) err-no-recovery-pending))
        (recovery-count (default-to u0 (map-get? account-recovery-count account)))
    )
        (asserts! (is-eq tx-sender (get guardian pending)) err-unauthorized)
        (asserts! (not (get executed pending)) err-already-recovered)
        (asserts! (>= block-height (+ (get initiated-at pending) (get time-lock-period config))) err-time-lock-active)
        
        (map-set pending-recoveries account (merge pending {executed: true}))
        
        (map-set recovery-history 
            {account: account, recovery-id: recovery-count}
            {
                old-owner: account,
                new-owner: (get new-owner pending),
                timestamp: block-height,
                guardian: (get guardian pending)
            }
        )
        
        (map-set account-recovery-count account (+ recovery-count u1))
        
        (map-set recovery-configs (get new-owner pending)
            {
                guardian: (get guardian config),
                time-lock-period: (get time-lock-period config),
                active: true,
                last-updated: block-height
            }
        )
        
        (map-delete recovery-configs account)
        (ok true)
    )
)

(define-public (cancel-recovery)
    (let ((pending (unwrap! (map-get? pending-recoveries tx-sender) err-no-recovery-pending)))
        (asserts! (not (get executed pending)) err-already-recovered)
        (map-delete pending-recoveries tx-sender)
        (ok true)
    )
)

(define-public (deactivate-recovery)
    (let ((config (unwrap! (map-get? recovery-configs tx-sender) err-not-found)))
        (asserts! (is-none (map-get? pending-recoveries tx-sender)) err-time-lock-active)
        (map-set recovery-configs tx-sender (merge config {active: false, last-updated: block-height}))
        (ok true)
    )
)

(define-public (reactivate-recovery)
    (let ((config (unwrap! (map-get? recovery-configs tx-sender) err-not-found)))
        (map-set recovery-configs tx-sender (merge config {active: true, last-updated: block-height}))
        (ok true)
    )
)

;; Admin functions
(define-public (set-min-time-lock (new-min uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (< new-min (var-get max-time-lock)) err-invalid-time-lock)
        (var-set min-time-lock new-min)
        (ok true)
    )
)

(define-public (set-max-time-lock (new-max uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (> new-max (var-get min-time-lock)) err-invalid-time-lock)
        (var-set max-time-lock new-max)
        (ok true)
    )
)

(define-public (set-recovery-fee (new-fee uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set recovery-fee new-fee)
        (ok true)
    )
)