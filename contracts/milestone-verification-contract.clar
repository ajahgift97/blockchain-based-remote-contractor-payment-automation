;; title: milestone-verification-contract
;; version: 1.0.0
;; summary: Smart contract to confirm task completion before payment execution
;; description: This contract manages milestone creation, submission tracking, and verification
;;              for contractor payments. It provides a transparent system for tracking work
;;              completion and approval workflows.

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-already-exists (err u103))
(define-constant err-invalid-status (err u104))
(define-constant err-already-submitted (err u105))
(define-constant err-already-approved (err u106))
(define-constant err-not-submitted (err u107))
(define-constant err-already-rejected (err u108))

;; Milestone status codes
(define-constant status-created u0)
(define-constant status-submitted u1)
(define-constant status-approved u2)
(define-constant status-rejected u3)

;; Data Variables
(define-data-var milestone-counter uint u0)
(define-data-var contract-paused bool false)

;; Data Maps

;; Milestone details
(define-map milestones
  { milestone-id: uint }
  {
    project-id: uint,
    contractor: principal,
    employer: principal,
    description: (string-ascii 256),
    amount: uint,
    status: uint,
    created-at: uint,
    submitted-at: uint,
    approved-at: uint,
    approver: (optional principal)
  }
)

;; Project details
(define-map projects
  { project-id: uint }
  {
    employer: principal,
    name: (string-ascii 128),
    total-milestones: uint,
    completed-milestones: uint,
    created-at: uint,
    active: bool
  }
)

;; Submission proofs
(define-map milestone-submissions
  { milestone-id: uint }
  {
    proof-hash: (string-ascii 64),
    submission-notes: (string-ascii 512),
    submitted-by: principal,
    submitted-at: uint
  }
)

;; Approver authorizations
(define-map authorized-approvers
  { project-id: uint, approver: principal }
  { authorized: bool }
)

;; Contractor verification
(define-map verified-contractors
  { contractor: principal }
  { verified: bool, verification-date: uint }
)

;; Project counter
(define-data-var project-counter uint u0)

;; Public Functions

;; Create a new project
(define-public (create-project (name (string-ascii 128)))
  (let
    (
      (project-id (+ (var-get project-counter) u1))
      (current-block stacks-block-height)
    )
    (asserts! (not (var-get contract-paused)) err-invalid-status)
    (map-set projects
      { project-id: project-id }
      {
        employer: tx-sender,
        name: name,
        total-milestones: u0,
        completed-milestones: u0,
        created-at: current-block,
        active: true
      }
    )
    (var-set project-counter project-id)
    (ok project-id)
  )
)

;; Register a new milestone
(define-public (create-milestone 
    (project-id uint)
    (contractor principal)
    (description (string-ascii 256))
    (amount uint)
  )
  (let
    (
      (milestone-id (+ (var-get milestone-counter) u1))
      (project (unwrap! (map-get? projects { project-id: project-id }) err-not-found))
      (current-block stacks-block-height)
    )
    (asserts! (not (var-get contract-paused)) err-invalid-status)
    (asserts! (is-eq tx-sender (get employer project)) err-unauthorized)
    (asserts! (get active project) err-invalid-status)
    (map-set milestones
      { milestone-id: milestone-id }
      {
        project-id: project-id,
        contractor: contractor,
        employer: tx-sender,
        description: description,
        amount: amount,
        status: status-created,
        created-at: current-block,
        submitted-at: u0,
        approved-at: u0,
        approver: none
      }
    )
    (map-set projects
      { project-id: project-id }
      (merge project { total-milestones: (+ (get total-milestones project) u1) })
    )
    (var-set milestone-counter milestone-id)
    (ok milestone-id)
  )
)

;; Submit milestone completion
(define-public (submit-milestone
    (milestone-id uint)
    (proof-hash (string-ascii 64))
    (notes (string-ascii 512))
  )
  (let
    (
      (milestone (unwrap! (map-get? milestones { milestone-id: milestone-id }) err-not-found))
      (current-block stacks-block-height)
    )
    (asserts! (not (var-get contract-paused)) err-invalid-status)
    (asserts! (is-eq tx-sender (get contractor milestone)) err-unauthorized)
    (asserts! (is-eq (get status milestone) status-created) err-already-submitted)
    (map-set milestone-submissions
      { milestone-id: milestone-id }
      {
        proof-hash: proof-hash,
        submission-notes: notes,
        submitted-by: tx-sender,
        submitted-at: current-block
      }
    )
    (map-set milestones
      { milestone-id: milestone-id }
      (merge milestone { 
        status: status-submitted,
        submitted-at: current-block
      })
    )
    (ok true)
  )
)

;; Approve milestone
(define-public (approve-milestone (milestone-id uint))
  (let
    (
      (milestone (unwrap! (map-get? milestones { milestone-id: milestone-id }) err-not-found))
      (project-id (get project-id milestone))
      (project (unwrap! (map-get? projects { project-id: project-id }) err-not-found))
      (is-employer (is-eq tx-sender (get employer milestone)))
      (is-authorized (default-to false (get authorized (map-get? authorized-approvers { project-id: project-id, approver: tx-sender }))))
      (current-block stacks-block-height)
    )
    (asserts! (not (var-get contract-paused)) err-invalid-status)
    (asserts! (or is-employer is-authorized) err-unauthorized)
    (asserts! (is-eq (get status milestone) status-submitted) err-not-submitted)
    (map-set milestones
      { milestone-id: milestone-id }
      (merge milestone {
        status: status-approved,
        approved-at: current-block,
        approver: (some tx-sender)
      })
    )
    (map-set projects
      { project-id: project-id }
      (merge project { completed-milestones: (+ (get completed-milestones project) u1) })
    )
    (ok true)
  )
)

;; Reject milestone
(define-public (reject-milestone (milestone-id uint))
  (let
    (
      (milestone (unwrap! (map-get? milestones { milestone-id: milestone-id }) err-not-found))
      (project-id (get project-id milestone))
      (is-employer (is-eq tx-sender (get employer milestone)))
      (is-authorized (default-to false (get authorized (map-get? authorized-approvers { project-id: project-id, approver: tx-sender }))))
    )
    (asserts! (not (var-get contract-paused)) err-invalid-status)
    (asserts! (or is-employer is-authorized) err-unauthorized)
    (asserts! (is-eq (get status milestone) status-submitted) err-not-submitted)
    (map-set milestones
      { milestone-id: milestone-id }
      (merge milestone {
        status: status-rejected,
        approver: (some tx-sender)
      })
    )
    (ok true)
  )
)

;; Authorize an approver for a project
(define-public (authorize-approver (project-id uint) (approver principal))
  (let
    (
      (project (unwrap! (map-get? projects { project-id: project-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get employer project)) err-unauthorized)
    (map-set authorized-approvers
      { project-id: project-id, approver: approver }
      { authorized: true }
    )
    (ok true)
  )
)

;; Revoke approver authorization
(define-public (revoke-approver (project-id uint) (approver principal))
  (let
    (
      (project (unwrap! (map-get? projects { project-id: project-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get employer project)) err-unauthorized)
    (map-set authorized-approvers
      { project-id: project-id, approver: approver }
      { authorized: false }
    )
    (ok true)
  )
)

;; Verify contractor
(define-public (verify-contractor (contractor principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set verified-contractors
      { contractor: contractor }
      { verified: true, verification-date: stacks-block-height }
    )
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

;; Get milestone details
(define-read-only (get-milestone (milestone-id uint))
  (map-get? milestones { milestone-id: milestone-id })
)

;; Get project details
(define-read-only (get-project (project-id uint))
  (map-get? projects { project-id: project-id })
)

;; Get submission details
(define-read-only (get-submission (milestone-id uint))
  (map-get? milestone-submissions { milestone-id: milestone-id })
)

;; Check if approver is authorized
(define-read-only (is-authorized-approver (project-id uint) (approver principal))
  (default-to false (get authorized (map-get? authorized-approvers { project-id: project-id, approver: approver })))
)

;; Check if contractor is verified
(define-read-only (is-verified-contractor (contractor principal))
  (default-to false (get verified (map-get? verified-contractors { contractor: contractor })))
)

;; Get milestone count
(define-read-only (get-milestone-count)
  (var-get milestone-counter)
)

;; Get project count
(define-read-only (get-project-count)
  (var-get project-counter)
)

;; Check if contract is paused
(define-read-only (is-paused)
  (var-get contract-paused)
)

;; Get contract owner
(define-read-only (get-contract-owner)
  contract-owner
)

