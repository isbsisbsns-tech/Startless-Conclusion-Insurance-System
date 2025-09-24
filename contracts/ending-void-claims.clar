;; Ending Void Claims Contract
;; Handle payouts when unbegun ends accidentally begin or end

;; Constants
(define-constant ERR_NOT_AUTHORIZED (err u300))
(define-constant ERR_POLICY_NOT_FOUND (err u301))
(define-constant ERR_INSUFFICIENT_BALANCE (err u302))
(define-constant ERR_CLAIM_ALREADY_EXISTS (err u303))
(define-constant ERR_CLAIM_NOT_FOUND (err u304))
(define-constant ERR_INVALID_CLAIM_AMOUNT (err u305))
(define-constant ERR_POLICY_EXPIRED (err u306))
(define-constant ERR_CLAIM_REJECTED (err u307))

;; Contract owner and fee collector
(define-constant CONTRACT_OWNER tx-sender)
(define-constant PROTOCOL_FEE u50) ;; 5% fee

;; Data structures
(define-map insurance-policies
    { policy-id: uint }
    {
        holder: principal,
        void-id: uint,
        coverage-amount: uint,
        premium-paid: uint,
        creation-block: uint,
        expiry-block: uint,
        policy-status: (string-ascii 20),
        claim-count: uint,
        risk-category: (string-ascii 30),
        deductible: uint
    }
)

(define-map void-breach-claims
    { claim-id: uint }
    {
        policy-id: uint,
        claimant: principal,
        breach-type: (string-ascii 30),
        claim-amount: uint,
        evidence-hash: (buff 32),
        submission-block: uint,
        claim-status: (string-ascii 20),
        assessor: (optional principal),
        payout-amount: uint,
        processing-fee: uint
    }
)

(define-map policy-premiums
    { risk-level: uint }
    {
        base-premium: uint,
        multiplier: uint,
        coverage-limit: uint,
        duration-months: uint
    }
)

(define-map authorized-assessors
    { assessor: principal }
    {
        active: bool,
        claims-assessed: uint,
        accuracy-score: uint,
        reputation: uint
    }
)

(define-map pool-reserves
    { pool-type: (string-ascii 20) }
    {
        total-balance: uint,
        reserved-claims: uint,
        available-balance: uint,
        last-updated: uint
    }
)

;; State variables
(define-data-var next-policy-id uint u1)
(define-data-var next-claim-id uint u1)
(define-data-var total-policies uint u0)
(define-data-var total-claims-paid uint u0)
(define-data-var claims-processing-active bool true)
(define-data-var max-coverage-per-policy uint u1000000) ;; 1M STX
(define-data-var protocol-treasury uint u0)

;; Read-only functions
(define-read-only (get-policy-info (policy-id uint))
    (map-get? insurance-policies { policy-id: policy-id })
)

(define-read-only (get-claim-info (claim-id uint))
    (map-get? void-breach-claims { claim-id: claim-id })
)

(define-read-only (get-premium-structure (risk-level uint))
    (map-get? policy-premiums { risk-level: risk-level })
)

(define-read-only (get-assessor-info (assessor principal))
    (map-get? authorized-assessors { assessor: assessor })
)

(define-read-only (get-pool-status (pool-type (string-ascii 20)))
    (map-get? pool-reserves { pool-type: pool-type })
)

(define-read-only (calculate-premium (coverage-amount uint) (risk-level uint) (duration uint))
    (match (map-get? policy-premiums { risk-level: risk-level })
        premium-info
        (let 
            (
                (base-premium (get base-premium premium-info))
                (multiplier (get multiplier premium-info))
                (coverage-factor (/ coverage-amount u10000))
                (duration-factor (/ duration u12))
            )
            (* (* base-premium multiplier) (* coverage-factor duration-factor))
        )
        u0
    )
)

(define-read-only (is-policy-active (policy-id uint))
    (match (map-get? insurance-policies { policy-id: policy-id })
        policy
        (and 
            (is-eq (get policy-status policy) "active")
            (< stacks-block-height (get expiry-block policy))
        )
        false
    )
)

(define-read-only (get-contract-stats)
    {
        total-policies: (var-get total-policies),
        total-claims-paid: (var-get total-claims-paid),
        processing-active: (var-get claims-processing-active),
        max-coverage: (var-get max-coverage-per-policy),
        treasury-balance: (var-get protocol-treasury)
    }
)

;; Private functions
(define-private (is-authorized-caller)
    (or (is-eq tx-sender CONTRACT_OWNER)
        (is-some (map-get? authorized-assessors { assessor: tx-sender }))
    )
)

(define-private (calculate-payout (claim-amount uint) (deductible uint))
    (if (> claim-amount deductible)
        (- claim-amount deductible)
        u0
    )
)

(define-private (update-pool-reserves (pool-type (string-ascii 20)) (amount-change int))
    (match (map-get? pool-reserves { pool-type: pool-type })
        pool-info
        (let 
            (
                (current-balance (get total-balance pool-info))
                (new-balance (if (> amount-change 0)
                                (+ current-balance (to-uint amount-change))
                                (if (> current-balance (to-uint (- amount-change)))
                                    (- current-balance (to-uint (- amount-change)))
                                    u0)))
                (reserved-amount (get reserved-claims pool-info))
            )
            (map-set pool-reserves
                { pool-type: pool-type }
                (merge pool-info {
                    total-balance: new-balance,
                    available-balance: (if (> new-balance reserved-amount)
                                         (- new-balance reserved-amount)
                                         u0),
                    last-updated: stacks-block-height
                })
            )
            true
        )
        (begin
            (map-set pool-reserves
                { pool-type: pool-type }
                {
                    total-balance: (if (> amount-change 0) (to-uint amount-change) u0),
                    reserved-claims: u0,
                    available-balance: (if (> amount-change 0) (to-uint amount-change) u0),
                    last-updated: stacks-block-height
                }
            )
            true
        )
    )
)

;; Public functions
(define-public (create-insurance-policy 
    (void-id uint) 
    (coverage-amount uint) 
    (duration-blocks uint)
    (risk-category (string-ascii 30)))
    (let 
        (
            (policy-id (var-get next-policy-id))
            (premium-amount (calculate-premium coverage-amount u100 duration-blocks))
        )
        (if (and 
                (<= coverage-amount (var-get max-coverage-per-policy))
                (> premium-amount u0)
                (> duration-blocks u0)
            )
            (begin
                ;; In a real implementation, premium would be transferred here
                (map-set insurance-policies
                    { policy-id: policy-id }
                    {
                        holder: tx-sender,
                        void-id: void-id,
                        coverage-amount: coverage-amount,
                        premium-paid: premium-amount,
                        creation-block: stacks-block-height,
                        expiry-block: (+ stacks-block-height duration-blocks),
                        policy-status: "active",
                        claim-count: u0,
                        risk-category: risk-category,
                        deductible: (/ coverage-amount u100) ;; 1% deductible
                    }
                )
                (var-set next-policy-id (+ policy-id u1))
                (var-set total-policies (+ (var-get total-policies) u1))
                (update-pool-reserves "main-pool" (to-int premium-amount))
                (ok policy-id)
            )
            ERR_INVALID_CLAIM_AMOUNT
        )
    )
)

(define-public (submit-void-breach-claim 
    (policy-id uint)
    (breach-type (string-ascii 30))
    (claim-amount uint)
    (evidence-hash (buff 32)))
    (match (map-get? insurance-policies { policy-id: policy-id })
        policy
        (if (and 
                (is-eq (get holder policy) tx-sender)
                (is-policy-active policy-id)
                (<= claim-amount (get coverage-amount policy))
                (var-get claims-processing-active)
            )
            (let 
                (
                    (claim-id (var-get next-claim-id))
                )
                (map-set void-breach-claims
                    { claim-id: claim-id }
                    {
                        policy-id: policy-id,
                        claimant: tx-sender,
                        breach-type: breach-type,
                        claim-amount: claim-amount,
                        evidence-hash: evidence-hash,
                        submission-block: stacks-block-height,
                        claim-status: "submitted",
                        assessor: none,
                        payout-amount: u0,
                        processing-fee: (/ claim-amount u200) ;; 0.5% processing fee
                    }
                )
                (var-set next-claim-id (+ claim-id u1))
                (ok claim-id)
            )
            ERR_INVALID_CLAIM_AMOUNT
        )
        ERR_POLICY_NOT_FOUND
    )
)

(define-public (assess-claim (claim-id uint) (approved bool) (payout-amount uint))
    (if (is-authorized-caller)
        (match (map-get? void-breach-claims { claim-id: claim-id })
            claim-info
            (match (map-get? insurance-policies { policy-id: (get policy-id claim-info) })
                policy
                (let 
                    (
                        (final-payout (if approved
                                        (calculate-payout payout-amount (get deductible policy))
                                        u0))
                        (processing-fee (get processing-fee claim-info))
                        (total-cost (+ final-payout processing-fee))
                    )
                    (if (and approved (> final-payout u0))
                        ;; Approve claim
                        (begin
                            (map-set void-breach-claims
                                { claim-id: claim-id }
                                (merge claim-info {
                                    claim-status: "approved",
                                    assessor: (some tx-sender),
                                    payout-amount: final-payout
                                })
                            )
                            (map-set insurance-policies
                                { policy-id: (get policy-id claim-info) }
                                (merge policy {
                                    claim-count: (+ (get claim-count policy) u1)
                                })
                            )
                            (update-pool-reserves "main-pool" (- (to-int total-cost)))
                            (var-set total-claims-paid (+ (var-get total-claims-paid) final-payout))
                            (var-set protocol-treasury (+ (var-get protocol-treasury) processing-fee))
                            (ok final-payout)
                        )
                        ;; Reject claim
                        (begin
                            (map-set void-breach-claims
                                { claim-id: claim-id }
                                (merge claim-info {
                                    claim-status: "rejected",
                                    assessor: (some tx-sender),
                                    payout-amount: u0
                                })
                            )
                            (ok u0)
                        )
                    )
                )
                ERR_POLICY_NOT_FOUND
            )
            ERR_CLAIM_NOT_FOUND
        )
        ERR_NOT_AUTHORIZED
    )
)

(define-public (add-authorized-assessor (assessor principal))
    (if (is-eq tx-sender CONTRACT_OWNER)
        (begin
            (map-set authorized-assessors
                { assessor: assessor }
                {
                    active: true,
                    claims-assessed: u0,
                    accuracy-score: u100,
                    reputation: u100
                }
            )
            (ok true)
        )
        ERR_NOT_AUTHORIZED
    )
)

(define-public (remove-authorized-assessor (assessor principal))
    (if (is-eq tx-sender CONTRACT_OWNER)
        (begin
            (map-delete authorized-assessors { assessor: assessor })
            (ok true)
        )
        ERR_NOT_AUTHORIZED
    )
)

(define-public (set-premium-structure 
    (risk-level uint)
    (base-premium uint)
    (multiplier uint)
    (coverage-limit uint))
    (if (is-eq tx-sender CONTRACT_OWNER)
        (begin
            (map-set policy-premiums
                { risk-level: risk-level }
                {
                    base-premium: base-premium,
                    multiplier: multiplier,
                    coverage-limit: coverage-limit,
                    duration-months: u12
                }
            )
            (ok true)
        )
        ERR_NOT_AUTHORIZED
    )
)

(define-public (toggle-claims-processing)
    (if (is-eq tx-sender CONTRACT_OWNER)
        (begin
            (var-set claims-processing-active (not (var-get claims-processing-active)))
            (ok (var-get claims-processing-active))
        )
        ERR_NOT_AUTHORIZED
    )
)

(define-public (update-max-coverage (new-max uint))
    (if (is-eq tx-sender CONTRACT_OWNER)
        (begin
            (var-set max-coverage-per-policy new-max)
            (ok new-max)
        )
        ERR_NOT_AUTHORIZED
    )
)

;; Initialize default premium structures
(map-set policy-premiums { risk-level: u100 } 
    { base-premium: u1000, multiplier: u1, coverage-limit: u100000, duration-months: u12 })
(map-set policy-premiums { risk-level: u200 } 
    { base-premium: u2000, multiplier: u2, coverage-limit: u200000, duration-months: u12 })
(map-set policy-premiums { risk-level: u300 } 
    { base-premium: u3000, multiplier: u3, coverage-limit: u500000, duration-months: u12 })

;; Initialize main pool
(map-set pool-reserves { pool-type: "main-pool" }
    { total-balance: u0, reserved-claims: u0, available-balance: u0, last-updated: stacks-block-height })

;; title: ending-void-claims
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

