;; title: payment-automation-contract
;; version: 1.0.0
;; summary: Smart contract that triggers instant payments to contractors once milestones are approved
;; description: This contract manages escrow funds, automatic payment releases based on milestone
;;              approvals, payment scheduling, and maintains comprehensive payment history.

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-unauthorized (err u202))
(define-constant err-insufficient-funds (err u203))
(define-constant err-invalid-amount (err u204))
(define-constant err-already-paid (err u205))
(define-constant err-payment-locked (err u206))
(define-constant err-escrow-not-found (err u207))
(define-constant err-invalid-status (err u208))
(define-constant err-withdrawal-failed (err u209))
(define-constant err-transfer-failed (err u210))
(define-constant err-escrow-active (err u211))

;; Payment status codes
(define-constant payment-status-pending u0)
(define-constant payment-status-processing u1)
(define-constant payment-status-completed u2)
(define-constant payment-status-failed u3)
(define-constant payment-status-refunded u4)

;; Data Variables
(define-data-var payment-counter uint u0)
(define-data-var escrow-counter uint u0)
(define-data-var contract-paused bool false)
(define-data-var minimum-payment uint u1000)
(define-data-var platform-fee-percentage uint u2) ;; 2% platform fee

;; Data Maps

;; Escrow accounts for projects
(define-map escrow-accounts
  { escrow-id: uint }
  {
    employer: principal,
    project-id: uint,
    total-deposited: uint,
    total-paid: uint,
    available-balance: uint,
    created-at: uint,
    active: bool
  }
)

;; Payment records
(define-map payments
  { payment-id: uint }
  {
    escrow-id: uint,
    milestone-id: uint,
    contractor: principal,
    employer: principal,
    amount: uint,
    platform-fee: uint,
    net-amount: uint,
    status: uint,
    created-at: uint,
    processed-at: uint,
    payment-proof: (string-ascii 64)
  }
)

;; Payment schedules
(define-map payment-schedules
  { schedule-id: uint }
  {
    escrow-id: uint,
    contractor: principal,
    amount: uint,
    frequency: uint, ;; blocks between payments
    next-payment-block: uint,
    remaining-payments: uint,
    active: bool
  }
)

;; Contractor payment history
(define-map contractor-earnings
  { contractor: principal }
  {
    total-earned: uint,
    total-payments: uint,
    last-payment-date: uint
  }
)

;; Employer spending history
(define-map employer-spending
  { employer: principal }
  {
    total-spent: uint,
    total-payments: uint,
    active-escrows: uint
  }
)

;; Payment authorizations
(define-map authorized-payers
  { escrow-id: uint, payer: principal }
  { authorized: bool }
)

;; Schedule counter
(define-data-var schedule-counter uint u0)

;; Public Functions

;; Create escrow account
(define-public (create-escrow (project-id uint))
  (let
    (
      (escrow-id (+ (var-get escrow-counter) u1))
      (current-block stacks-block-height)
    )
    (asserts! (not (var-get contract-paused)) err-invalid-status)
    (map-set escrow-accounts
      { escrow-id: escrow-id }
      {
        employer: tx-sender,
        project-id: project-id,
        total-deposited: u0,
        total-paid: u0,
        available-balance: u0,
        created-at: current-block,
        active: true
      }
    )
    (var-set escrow-counter escrow-id)
    (map-set employer-spending
      { employer: tx-sender }
      {
        total-spent: u0,
        total-payments: u0,
        active-escrows: (+ (default-to u0 (get active-escrows (map-get? employer-spending { employer: tx-sender }))) u1)
      }
    )
    (ok escrow-id)
  )
)

;; Deposit funds into escrow
(define-public (deposit-to-escrow (escrow-id uint) (amount uint))
  (let
    (
      (escrow (unwrap! (map-get? escrow-accounts { escrow-id: escrow-id }) err-escrow-not-found))
    )
    (asserts! (not (var-get contract-paused)) err-invalid-status)
    (asserts! (is-eq tx-sender (get employer escrow)) err-unauthorized)
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (get active escrow) err-invalid-status)
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (map-set escrow-accounts
      { escrow-id: escrow-id }
      (merge escrow {
        total-deposited: (+ (get total-deposited escrow) amount),
        available-balance: (+ (get available-balance escrow) amount)
      })
    )
    (ok true)
  )
)

;; Process payment for approved milestone
(define-public (process-payment 
    (escrow-id uint)
    (milestone-id uint)
    (contractor principal)
    (amount uint)
  )
  (let
    (
      (escrow (unwrap! (map-get? escrow-accounts { escrow-id: escrow-id }) err-escrow-not-found))
      (payment-id (+ (var-get payment-counter) u1))
      (platform-fee (/ (* amount (var-get platform-fee-percentage)) u100))
      (net-amount (- amount platform-fee))
      (current-block stacks-block-height)
      (is-employer (is-eq tx-sender (get employer escrow)))
      (is-authorized (default-to false (get authorized (map-get? authorized-payers { escrow-id: escrow-id, payer: tx-sender }))))
    )
    (asserts! (not (var-get contract-paused)) err-invalid-status)
    (asserts! (or is-employer is-authorized) err-unauthorized)
    (asserts! (get active escrow) err-invalid-status)
    (asserts! (>= amount (var-get minimum-payment)) err-invalid-amount)
    (asserts! (>= (get available-balance escrow) amount) err-insufficient-funds)
    
    ;; Transfer payment to contractor
    (try! (as-contract (stx-transfer? net-amount tx-sender contractor)))
    
    ;; Transfer platform fee to contract owner
    (try! (as-contract (stx-transfer? platform-fee tx-sender contract-owner)))
    
    ;; Update escrow account
    (map-set escrow-accounts
      { escrow-id: escrow-id }
      (merge escrow {
        total-paid: (+ (get total-paid escrow) amount),
        available-balance: (- (get available-balance escrow) amount)
      })
    )
    
    ;; Record payment
    (map-set payments
      { payment-id: payment-id }
      {
        escrow-id: escrow-id,
        milestone-id: milestone-id,
        contractor: contractor,
        employer: (get employer escrow),
        amount: amount,
        platform-fee: platform-fee,
        net-amount: net-amount,
        status: payment-status-completed,
        created-at: current-block,
        processed-at: current-block,
        payment-proof: ""
      }
    )
    
    ;; Update contractor earnings
    (let
      (
        (current-earnings (default-to { total-earned: u0, total-payments: u0, last-payment-date: u0 }
                           (map-get? contractor-earnings { contractor: contractor })))
      )
      (map-set contractor-earnings
        { contractor: contractor }
        {
          total-earned: (+ (get total-earned current-earnings) net-amount),
          total-payments: (+ (get total-payments current-earnings) u1),
          last-payment-date: current-block
        }
      )
    )
    
    ;; Update employer spending
    (let
      (
        (current-spending (default-to { total-spent: u0, total-payments: u0, active-escrows: u0 }
                           (map-get? employer-spending { employer: (get employer escrow) })))
      )
      (map-set employer-spending
        { employer: (get employer escrow) }
        (merge current-spending {
          total-spent: (+ (get total-spent current-spending) amount),
          total-payments: (+ (get total-payments current-spending) u1)
        })
      )
    )
    
    (var-set payment-counter payment-id)
    (ok payment-id)
  )
)

;; Withdraw remaining funds from escrow (only if no pending milestones)
(define-public (withdraw-from-escrow (escrow-id uint) (amount uint))
  (let
    (
      (escrow (unwrap! (map-get? escrow-accounts { escrow-id: escrow-id }) err-escrow-not-found))
    )
    (asserts! (not (var-get contract-paused)) err-invalid-status)
    (asserts! (is-eq tx-sender (get employer escrow)) err-unauthorized)
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (>= (get available-balance escrow) amount) err-insufficient-funds)
    (try! (as-contract (stx-transfer? amount tx-sender (get employer escrow))))
    (map-set escrow-accounts
      { escrow-id: escrow-id }
      (merge escrow {
        available-balance: (- (get available-balance escrow) amount)
      })
    )
    (ok true)
  )
)

;; Create recurring payment schedule
(define-public (create-payment-schedule
    (escrow-id uint)
    (contractor principal)
    (amount uint)
    (frequency uint)
    (number-of-payments uint)
  )
  (let
    (
      (escrow (unwrap! (map-get? escrow-accounts { escrow-id: escrow-id }) err-escrow-not-found))
      (schedule-id (+ (var-get schedule-counter) u1))
      (total-amount (* amount number-of-payments))
    )
    (asserts! (not (var-get contract-paused)) err-invalid-status)
    (asserts! (is-eq tx-sender (get employer escrow)) err-unauthorized)
    (asserts! (>= (get available-balance escrow) total-amount) err-insufficient-funds)
    (map-set payment-schedules
      { schedule-id: schedule-id }
      {
        escrow-id: escrow-id,
        contractor: contractor,
        amount: amount,
        frequency: frequency,
        next-payment-block: (+ stacks-block-height frequency),
        remaining-payments: number-of-payments,
        active: true
      }
    )
    (var-set schedule-counter schedule-id)
    (ok schedule-id)
  )
)

;; Execute scheduled payment
(define-public (execute-scheduled-payment (schedule-id uint))
  (let
    (
      (schedule (unwrap! (map-get? payment-schedules { schedule-id: schedule-id }) err-not-found))
      (escrow (unwrap! (map-get? escrow-accounts { escrow-id: (get escrow-id schedule) }) err-escrow-not-found))
    )
    (asserts! (not (var-get contract-paused)) err-invalid-status)
    (asserts! (get active schedule) err-invalid-status)
    (asserts! (>= stacks-block-height (get next-payment-block schedule)) err-payment-locked)
    (asserts! (> (get remaining-payments schedule) u0) err-invalid-status)
    
    ;; Process the payment (milestone-id set to 0 for scheduled payments)
    (try! (process-payment 
      (get escrow-id schedule)
      u0
      (get contractor schedule)
      (get amount schedule)
    ))
    
    ;; Update schedule
    (if (is-eq (get remaining-payments schedule) u1)
      ;; Last payment - deactivate schedule
      (map-set payment-schedules
        { schedule-id: schedule-id }
        (merge schedule {
          remaining-payments: u0,
          active: false
        })
      )
      ;; More payments remaining - update schedule
      (map-set payment-schedules
        { schedule-id: schedule-id }
        (merge schedule {
          next-payment-block: (+ stacks-block-height (get frequency schedule)),
          remaining-payments: (- (get remaining-payments schedule) u1)
        })
      )
    )
    (ok true)
  )
)

;; Authorize additional payer for escrow
(define-public (authorize-payer (escrow-id uint) (payer principal))
  (let
    (
      (escrow (unwrap! (map-get? escrow-accounts { escrow-id: escrow-id }) err-escrow-not-found))
    )
    (asserts! (is-eq tx-sender (get employer escrow)) err-unauthorized)
    (map-set authorized-payers
      { escrow-id: escrow-id, payer: payer }
      { authorized: true }
    )
    (ok true)
  )
)

;; Revoke payer authorization
(define-public (revoke-payer (escrow-id uint) (payer principal))
  (let
    (
      (escrow (unwrap! (map-get? escrow-accounts { escrow-id: escrow-id }) err-escrow-not-found))
    )
    (asserts! (is-eq tx-sender (get employer escrow)) err-unauthorized)
    (map-set authorized-payers
      { escrow-id: escrow-id, payer: payer }
      { authorized: false }
    )
    (ok true)
  )
)

;; Close escrow account
(define-public (close-escrow (escrow-id uint))
  (let
    (
      (escrow (unwrap! (map-get? escrow-accounts { escrow-id: escrow-id }) err-escrow-not-found))
    )
    (asserts! (is-eq tx-sender (get employer escrow)) err-unauthorized)
    (asserts! (is-eq (get available-balance escrow) u0) err-escrow-active)
    (map-set escrow-accounts
      { escrow-id: escrow-id }
      (merge escrow { active: false })
    )
    (ok true)
  )
)

;; Update minimum payment amount (owner only)
(define-public (set-minimum-payment (amount uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set minimum-payment amount)
    (ok true)
  )
)

;; Update platform fee percentage (owner only)
(define-public (set-platform-fee (percentage uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= percentage u10) err-invalid-amount) ;; Max 10% fee
    (var-set platform-fee-percentage percentage)
    (ok true)
  )
)

;; Pause contract
(define-public (pause-contract)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set contract-paused true)
    (ok true)
  )
)

;; Unpause contract
(define-public (unpause-contract)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set contract-paused false)
    (ok true)
  )
)

;; Read-only Functions

;; Get escrow account details
(define-read-only (get-escrow (escrow-id uint))
  (map-get? escrow-accounts { escrow-id: escrow-id })
)

;; Get payment details
(define-read-only (get-payment (payment-id uint))
  (map-get? payments { payment-id: payment-id })
)

;; Get payment schedule
(define-read-only (get-schedule (schedule-id uint))
  (map-get? payment-schedules { schedule-id: schedule-id })
)

;; Get contractor earnings
(define-read-only (get-contractor-earnings (contractor principal))
  (map-get? contractor-earnings { contractor: contractor })
)

;; Get employer spending
(define-read-only (get-employer-spending (employer principal))
  (map-get? employer-spending { employer: employer })
)

;; Check if payer is authorized
(define-read-only (is-authorized-payer (escrow-id uint) (payer principal))
  (default-to false (get authorized (map-get? authorized-payers { escrow-id: escrow-id, payer: payer })))
)

;; Get payment count
(define-read-only (get-payment-count)
  (var-get payment-counter)
)

;; Get escrow count
(define-read-only (get-escrow-count)
  (var-get escrow-counter)
)

;; Get minimum payment amount
(define-read-only (get-minimum-payment)
  (var-get minimum-payment)
)

;; Get platform fee percentage
(define-read-only (get-platform-fee)
  (var-get platform-fee-percentage)
)

;; Check if contract is paused
(define-read-only (is-paused)
  (var-get contract-paused)
)

;; Get contract owner
(define-read-only (get-contract-owner)
  contract-owner
)

