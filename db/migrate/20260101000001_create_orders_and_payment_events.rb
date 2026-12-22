class CreateOrdersAndPaymentEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :orders do |t|
      t.integer :total_cents, null: false
      t.integer :amount_paid_cents, null: false, default: 0
      t.timestamps
    end

    create_table :payment_events do |t|
      t.string :event_id, null: false
      t.references :order, null: false, foreign_key: true
      t.integer :amount_cents, null: false
      t.timestamps
    end

    # Not unique: this is the schema the bug lived in.
    add_index :payment_events, :event_id
  end
end
